# Local LLM Development Environment

A streamlined setup for running local LLMs with llama.cpp and developing with AI assistants like opencode and Claude.

## Architecture

```
Host → vibe.sh → devenv-ai container → run-llama.cpp.sh → llama-server (port 11433)
```

## Quick Start

### 1. Launch the Dev Container

```bash
./vibe.sh
```

This starts a Docker container with:
- Docker-in-Docker support
- GPU passthrough (if available)
- Auto-mounted tool directories (Claude, opencode)
- X11 forwarding for GUI apps

### 2. Launch the LLM Server (inside container)

```bash
./run-llama.cpp.sh
```

Interactive prompts will guide you through:
1. **Docker image selection** - Choose a llama.cpp image
2. **Model selection** - Pick from GGUF models in `~/ggufs`
3. **Context size** - Select standard, 512k, or 1M (with YaRN scaling)
4. **Mode** - thinking, coding, fast, or reasoning
5. **Server mode** - standard or agentic (with continuous batching)
6. **Vision** - Enable multimodal projector if available

## Configuration

### Models

Place GGUF models in `~/ggufs`:

```
~/ggufs/
├── qwen3.5-27b/
│   ├── qwen3.5-27b-q4_k_m.gguf
│   └── mmproj-q4_k_m.gguf
└── llama3.1-8b/
    └── llama-3.1-8b-instruct-q4_k_m.gguf
```

### Context Size Rules

| Model | VRAM ≥ 20GB | VRAM < 20GB |
|-------|-------------|-------------|
| 27B   | 262144      | 49152       |
| 9B    | 262144      | 262144      |
| 35B   | 65536       | 65536       |
| Other | 32768       | 32768       |

### Mode Settings

| Mode      | Temperature | Thinking |
|-----------|-------------|----------|
| thinking  | 1.0         | enabled  |
| coding    | 0.6         | enabled  |
| fast      | 0.7         | disabled |
| reasoning | 1.0         | disabled |

## Configuring opencode

Create/edit `~/.config/opencode/opencode.json`:

```json
{
  "$schema": "https://opencode.ai/config.json",
  "provider": {
    "llamacpp": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "llama.cpp (local)",
      "options": {
        "baseURL": "http://127.0.0.1:11433/v1"
      },
      "models": {
        "local-model": {
          "name": "Local GGUF Model",
          "limit": {
            "context": 65536,
            "output": 16768
          }
        }
      }
    }
  },
  "model": "local-model"
}
```

### Key Settings

- **baseURL**: Must match llama-server address (default: `http://127.0.0.1:11433/v1`)
- **context**: Match your model's context window (e.g., 262144 for 256K)
- **output**: Maximum tokens to generate (e.g., 16768)

### Adjusting Context Limits

Update the `context` and `output` values based on your selected model:

```json
"limit": {
  "context": 262144,
  "output": 65536
}
```

## Build & Lint

Validate shell scripts:

```bash
bash -n run-llama.cpp.sh && bash -n vibe.sh
shellcheck run-llama.cpp.sh vibe.sh
```

## Troubleshooting

### GPU not detected
Ensure `docker info` shows `nvidia` runtime.

### Port already in use
llama-server uses port 11433 by default. Stop any conflicting services.

### Models not found
Verify models are in `~/ggufs` with `.gguf` extension.
