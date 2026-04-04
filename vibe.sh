#!/usr/bin/env bash

# 🎯 Slick devenv-ai launcher for Docker development environments
# Select image, volumes, and automatically detect GPU support.

set -eu pipefail
shopt -s nullglob

# ----------------------------
# Dependency & Environment Check
# ----------------------------
command -v docker >/dev/null 2>&1 || { echo "❌ Error: 'docker' is required but not installed."; exit 1; }
command -v xhost >/dev/null 2>&1 || { echo "⚠️  Warning: 'xhost' not found. GUI apps may not work."; }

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
# 2️⃣ Build Volume Mounts
# ----------------------------
VOLUMES=""
ANTHROPIC_VARS=""

[[ -d "$HOME/.config" ]] && VOLUMES="$VOLUMES -v $HOME/.config:/root/.config:ro"
[[ -d "$HOME/.claude" ]] && VOLUMES="$VOLUMES -v $HOME/.claude:/root/.claude"
[[ -x "$HOME/.opencode/bin/opencode" ]] && {
    echo "🔧 opencode binary found, adding to PATH"
    PATH_EXTRAS="/root/.local/bin:/root/.opencode/bin"
} || PATH_EXTRAS="/root/.local/bin"
[[ -d "$HOME/.opencode" ]] && VOLUMES="$VOLUMES -v $HOME/.opencode:/root/.opencode"
[[ -x "$HOME/.claudecode/bin/claude" ]] && {
    echo "🔧 claude binary found, adding to PATH and enabling Anthropic emulation"
    PATH_EXTRAS="${PATH_EXTRAS:+$PATH_EXTRAS:}/root/.claudecode/bin"
    ANTHROPIC_VARS="-e ANTHROPIC_AUTH_TOKEN=ollama -e ANTHROPIC_API_KEY= -e ANTHROPIC_BASE_URL=http://localhost:11433"
}
[[ -d "$HOME/.claudecode" ]] && VOLUMES="$VOLUMES -v $HOME/.claudecode:/root/.claudecode"
[[ -d "$HOME/.local" ]] && VOLUMES="$VOLUMES -v $HOME/.local:/root/.local"
[[ -f "$HOME/.bashrc" ]] && VOLUMES="$VOLUMES -v $HOME/.bashrc:/root/.bashrc:ro"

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
if ! command -v xhost >/dev/null 2>&1; then
    echo "❌ Error: xhost not found. GUI apps will not work."
    exit 1
fi
xhost +local:docker 2>&1 || { echo "⚠️  Warning: Could not configure X11 access."; }

# ----------------------------
# 5️⃣ Display Configuration Summary
# ----------------------------
printf "\n🔧 Docker container parameters:\n"
printf "  📦 Image: %s\n" "$IMAGE"
printf "  📁 Working dir: /workspace\n"
printf "  🖥️  DISPLAY: $DISPLAY\n"
printf "  🛠️  PATH extras: %s\n" "${PATH_EXTRAS#/:}"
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

docker run --rm -it \
    --network host --cap-add=SYS_PTRACE --security-opt seccomp=unconfined \
    $GPU_FLAGS \
    -v "$PWD:/workspace" \
    -e PATH="$PATH_EXTRAS:$PATH" \
    $ANTHROPIC_VARS \
    $VOLUMES \
    -v /var/run/docker.sock:/var/run/docker.sock \
    -e DISPLAY=$DISPLAY \
    -e COLORTERM=truecolor \
    -v /tmp/.X11-unix:/tmp/.X11-unix \
    -w /workspace \
    "$IMAGE" || { echo "❌ Error: Failed to start Docker container."; exit 1; }
