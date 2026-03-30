#!/bin/bash

# Create shared apt cache directories for persistent caching across builds
mkdir -p $HOME/docker-apt/cache
mkdir -p $HOME/docker-apt/lists

# Build volume mounts for existing directories
VOLUMES=""
ANTHROPIC_VARS=""
PATH_EXTRAS="/root/.local/bin"

[[ -d "$HOME/.config" ]] && VOLUMES="$VOLUMES -v $HOME/.config:/root/.config:ro"
[[ -d "$HOME/.claude" ]] && VOLUMES="$VOLUMES -v $HOME/.claude:/root/.claude"
[[ -x "$HOME/.opencode/bin/opencode" ]] && PATH_EXTRAS="$PATH_EXTRAS:/root/.opencode/bin"
[[ -d "$HOME/.opencode" ]] && VOLUMES="$VOLUMES -v $HOME/.opencode:/root/.opencode"
[[ -x "$HOME/.claudecode/bin/claude" ]] && {
  PATH_EXTRAS="$PATH_EXTRAS:/root/.claudecode/bin"
  ANTHROPIC_VARS="-e ANTHROPIC_AUTH_TOKEN=ollama -e ANTHROPIC_API_KEY= -e ANTHROPIC_BASE_URL=http://localhost:11433"
}
[[ -d "$HOME/.claudecode" ]] && VOLUMES="$VOLUMES -v $HOME/.claudecode:/root/.claudecode"
[[ -d "$HOME/.local" ]] && VOLUMES="$VOLUMES -v $HOME/.local:/root/.local"
[[ -f "$HOME/.bashrc" ]] && VOLUMES="$VOLUMES -v $HOME/.bashrc:/root/.bashrc:ro"
[[ -d "$HOME/docker-apt/cache" ]] && VOLUMES="$VOLUMES -v $HOME/docker-apt/cache:/var/cache/apt/archives"
[[ -d "$HOME/docker-apt/list" ]] && VOLUMES="$VOLUMES -v $HOME/docker-apt/list:/var/lib/apt/lists"

# Check if Docker supports GPU runtime
GPU_FLAGS=""
if docker info 2>/dev/null | grep -q "nvidia"; then
  GPU_FLAGS="--gpus all"
fi

# Default image, can be overridden via DEVENV_AI_IMAGE env var
IMAGE="${DEVENV_AI_IMAGE:-devenv-ai:v1.0.0}"

xhost +local:docker

printf "\n🔧 Docker container parameters:\n"
printf "  📦 Image: %s\n" "$IMAGE"
printf "  📁 Working dir: /workspace\n"
printf "  🖥️  DISPLAY: $DISPLAY\n"
printf "  🛠️  PATH extras: $PATH_EXTRAS\n"
if [[ -n "$GPU_FLAGS" ]]; then
  printf "  🎮 GPU: %s\n" "$GPU_FLAGS"
fi
if [[ -n "$ANTHROPIC_VARS" ]]; then
  printf "  🤖 Anthropic: enabled\n"
fi
printf "\n  📂 Volumes (host → container):\n"
if [[ -n "$VOLUMES" ]]; then
  printf "%s\n" "$VOLUMES" | sed 's/-v /    /g' | sed 's/:ro$/ → [ro]/g' | sed 's/:rw$/ → [rw]/g' | sed 's/:/ → /g'
fi
printf "    /var/run/docker.sock → /var/run/docker.sock\n"
printf "    /tmp/.X11-unix → /tmp/.X11-unix\n"

docker run --rm -it \
   --network host --cap-add=SYS_PTRACE --security-opt seccomp=unconfined \
   $GPU_FLAGS \
   -v $PWD:/workspace \
   -e PATH="$PATH_EXTRAS:$PATH" \
   $ANTHROPIC_VARS \
   $VOLUMES \
   -v /var/run/docker.sock:/var/run/docker.sock \
   -e DISPLAY=$DISPLAY \
   -e COLORTERM=truecolor \
   -v /tmp/.X11-unix:/tmp/.X11-unix \
   -w /workspace \
   "$IMAGE"
