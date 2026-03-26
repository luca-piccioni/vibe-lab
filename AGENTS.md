# Development Guidelines

## Architecture
```
Host → vibe.sh → devenv-ai container → run-llama.cpp.sh → llama-server (port 11433)
```

### vibe.sh
- Launches devenv-ai dev container with Docker-in-Docker
- Auto-mounts tool directories (Claude, opencode)
- Configures Anthropic API passthrough to localhost:11433

### run-llama.cpp.sh
- Selects llama.cpp Docker image and GGUF model via fzf
- Auto-computes context size from GPU VRAM
- Launches llama-server on port 11433

## Build/Lint Commands
```bash
bash -n run-llama.cpp.sh && bash -n vibe.sh
shellcheck run-llama.cpp.sh vibe.sh
```

## Code Style
- `set -eu pipefail`, quote all vars, `[[ ]]` for conditionals
- UPPER_SNAKE_CASE constants, PascalCase selections, snake_case functions

## Usage
```bash
./vibe.sh          # Start dev container
./run-llama.cpp.sh  # Launch model server inside
```
