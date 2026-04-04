#!/usr/bin/env bash

# 🎯 Slick devenv-ai launcher for Docker development environments
# Select image, volumes, and automatically detect GPU support.

set -eu pipefail
shopt -s nullglob

CONFIG_FILE="$HOME/.vibe.shrc"

load_config() {
    if [[ -f "$CONFIG_FILE" ]]; then
        source <(grep -E '^[A-Z_]+=' "$CONFIG_FILE")
    fi
}

save_config() {
    local key="$1"
    local value="$2"
    local tmpfile="${CONFIG_FILE}.tmp"
    
    if [[ -f "$CONFIG_FILE" ]]; then
        grep -v "^${key}=" "$CONFIG_FILE" > "$tmpfile" || true
    else
        : > "$tmpfile"
    fi
    
    echo "${key}=${value}" >> "$tmpfile"
    mv "$tmpfile" "$CONFIG_FILE"
}

load_config

# ----------------------------
# 1️⃣ Select Docker Image
# ----------------------------
IMAGE=$(docker images --format "{{.Repository}}:{{.Tag}}" \
    | grep -iE "devenv-ai|dev" \
    | fzf --prompt="Select image > " || true)

if [[ -z "$IMAGE" ]]; then
    echo "ℹ️  No matching images found, using default..."
    IMAGE="${DEVENV_AI_IMAGE:-devenv-ai:v1.0.0}"
fi
echo "✅ Selected image: $IMAGE"

# ----------------------------
# 2️⃣ Build Volume Mounts & PATH
# ----------------------------
VOLUMES=""
ANTHROPIC_VARS=""
declare -a PATH_EXTRAS_ARR=("/root/.local/bin")

WORKSPACE_PATH="${WORKSPACE_PATH:-$PWD}"

[[ -d "$HOME/.config" ]] && VOLUMES="$VOLUMES -v $HOME/.config:/root/.config:ro"
[[ -d "$HOME/.claude" ]] && VOLUMES="$VOLUMES -v $HOME/.claude:/root/.claude"
[[ -x "$HOME/.opencode/bin/opencode" ]] && {
    echo "🔧 opencode binary found, adding to PATH"
    PATH_EXTRAS_ARR+=("/root/.opencode/bin")
}
[[ -d "$HOME/.opencode" ]] && VOLUMES="$VOLUMES -v $HOME/.opencode:/root/.opencode"
[[ -x "$HOME/.claudecode/bin/claude" ]] && {
    echo "🔧 claude binary found, adding to PATH and enabling Anthropic emulation"
    PATH_EXTRAS_ARR+=("/root/.claudecode/bin")
    ANTHROPIC_VARS="-e ANTHROPIC_AUTH_TOKEN=ollama -e ANTHROPIC_API_KEY= -e ANTHROPIC_BASE_URL=http://localhost:11433"
}
[[ -d "$HOME/.claudecode" ]] && VOLUMES="$VOLUMES -v $HOME/.claudecode:/root/.claudecode"
[[ -d "$HOME/.local" ]] && VOLUMES="$VOLUMES -v $HOME/.local:/root/.local"
[[ -f "$HOME/.bashrc" ]] && VOLUMES="$VOLUMES -v $HOME/.bashrc:/root/.bashrc:ro"

PATH_EXTRAS=$(printf "/%s:" "${PATH_EXTRAS_ARR[@]}")
PATH_EXTRAS="${PATH_EXTRAS%/}"

echo "📂 Volumes configured"

# ----------------------------
# 3️⃣ Detect GPU Support
# ----------------------------
GPU_FLAGS=""
if docker info 2>&1 | grep -qi "nvidia"; then
    GPU_FLAGS="--gpus all"
    echo "🎮 GPU support detected, enabling passthrough"
fi

# ----------------------------
# 4️⃣ Configure X11 Access
# ----------------------------
X11_ENABLED="${SKIP_X11:-false}"

if [[ "$X11_ENABLED" != "true" ]]; then
    if ! command -v xhost >/dev/null 2>&1; then
        echo "❌ Error: xhost not found. GUI apps will not work."
        exit 1
    fi
    xhost +local:docker 2>&1 || { echo "⚠️  Warning: Could not configure X11 access."; }
fi

# Setup cleanup trap to revoke xhost access on exit
cleanup() {
    if [[ "$X11_ENABLED" != "true" ]]; then
        xhost -local:docker 2>/dev/null || true
    fi
}
trap cleanup EXIT

# ----------------------------
# 5️⃣ Display Configuration Summary
# ----------------------------
printf "\n🔧 Docker container parameters:\n"
printf "  📦 Image: %s\n" "$IMAGE"
printf "  📁 Working dir: /workspace (host: %s)\n" "$WORKSPACE_PATH"
printf "  🛠️  PATH extras: %s\n" "${PATH_EXTRAS#/:}"
if [[ "$X11_ENABLED" != "true" ]]; then
    printf "  🖥️  DISPLAY: $DISPLAY\n"
fi
if [[ -n "$GPU_FLAGS" ]]; then
    printf "  🎮 GPU: enabled\n"
fi
if [[ -n "$ANTHROPIC_VARS" ]]; then
    printf "  🤖 Anthropic emulation: enabled\n"
fi

printf "\n  📂 Volumes (host → container):\n"
if [[ -n "$VOLUMES" ]]; then
    printf "%s\n" "$VOLUMES" | sed 's/-v /    /g' | sed 's/:ro$/ → [ro]/g' | sed 's/:rw$/ → [rw]/g' | sed 's/:/ → /g'
fi
printf "    /var/run/docker.sock → /var/run/docker.sock\n"
printf "    /tmp/.X11-unix → /tmp/.X11-unix\n"

# ----------------------------
# 6️⃣ Validate Image Exists
# ----------------------------
if ! docker inspect "$IMAGE" >/dev/null 2>&1; then
    echo "❌ Error: Image '$IMAGE' not found."
    exit 1
fi

# ----------------------------
# 7️⃣ Launch Container
# ----------------------------
echo "🚀 Launching dev environment..."

X11_VOLUMES=""
if [[ "$X11_ENABLED" != "true" ]]; then
    X11_VOLUMES="-e DISPLAY=$DISPLAY -v /tmp/.X11-unix:/tmp/.X11-unix"
fi

docker run --rm -it \
    --network host --cap-add=SYS_PTRACE --security-opt seccomp=unconfined \
    $GPU_FLAGS \
    -v "$WORKSPACE_PATH:/workspace" \
    -e PATH="$PATH_EXTRAS:$PATH" \
    $ANTHROPIC_VARS \
    $VOLUMES \
    -v /var/run/docker.sock:/var/run/docker.sock \
    $X11_VOLUMES \
    -e COLORTERM=truecolor \
    -w /workspace \
    "$IMAGE" || { echo "❌ Error: Failed to start Docker container."; exit 1; }
