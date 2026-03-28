#!/usr/bin/env bash

# 🎯 Slick llama.cpp launcher for GGUF models on CUDA
# Select image, model, thinking mode, agentic mode, and automatically compute ctx size.

set -eu pipefail

MODELS_DIR=~/ggufs
DEFAULT_BATCH=
LLAMA_ARGS=""

# ----------------------------
# 1️⃣ Select Docker image
# ----------------------------
LLAMA_IMAGE=$(docker images --format "{{.Repository}}:{{.Tag}}" \
    | grep -i llama \
    | fzf --prompt="Select llama image > ")
echo "✅ Selected image: $LLAMA_IMAGE"

# ----------------------------
# 2️⃣ Select model directory and file
# ----------------------------
# First select model directory
MODEL_DIR=$(ls -1 "$MODELS_DIR" | fzf --prompt="Select model > ")
if [[ -z "$MODEL_DIR" ]]; then
    echo "❌ No model directories found in $MODELS_DIR"
    exit 1
fi

# Then select quantization file within that directory (excluding mmproj files)
GGUF_FILE=$(ls -1 "$MODELS_DIR/$MODEL_DIR"/{*.gguf,mmproj-*.gguf} 2>/dev/null | \
    grep -v '^.*mmproj-' | xargs -n1 basename | fzf --prompt="Select quantization > ")
if [[ -z "$GGUF_FILE" ]]; then
    echo "❌ No GGUF files found in $MODELS_DIR/$MODEL_DIR"
    exit 1
fi

MODEL="$MODEL_DIR/$GGUF_FILE"
echo "✅ Selected model: $MODEL in directory $MODEL_DIR"

# ----------------------------
# 3.1️⃣ Compute Dynamic Batch Size
# ----------------------------
# Più il modello è grande, più riduciamo il batch per salvare VRAM
if [[ "$MODEL" == *9B* ]]; then
    BATCH_ARGS="-b 4096 -ub 1024"
elif [[ "$MODEL" == *14B* ]] || [[ "$MODEL" == *24B* ]]; then
    BATCH_ARGS="-b 2048 -ub 1024"
elif [[ "$MODEL" == *27B* ]] || [[ "$MODEL" == *32B* ]]; then
    BATCH_ARGS="-b 2048 -ub 512"
else
    BATCH_ARGS="-b 1024 -ub 512"
fi

BATCH_BASE="-np 1 $BATCH_ARGS -fa on --fit on --fit-target 768"

MODE=$(printf "q4\nq8\ndefault" | fzf --prompt="Select KV Cache Mode > ")

CACHE_ARGS=""
if   [[ "$MODE" == "q4" ]]; then
    CACHE_ARGS="--cache-type-k q4_0 --cache-type-v q4_0"
elif [[ "$MODE" == "q8" ]]; then
    CACHE_ARGS="--cache-type-k q8_0 --cache-type-v q8_0"
fi

if [[ -n "$CACHE_ARGS" ]]; then
    DEFAULT_BATCH="$BATCH_BASE $CACHE_ARGS"
else
    DEFAULT_BATCH="$BATCH_BASE"
fi

# ----------------------------
# 3️⃣ Compute context size & YaRN Selection
# ----------------------------
get_vram_mb() {
    nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits | head -n1
}

VRAM=$(get_vram_mb)
echo "💾 GPU VRAM: ${VRAM} MB"

# Detect model family
is_qwen35_model() { [[ "$MODEL_DIR" == *Qwen3.5* ]]; }
is_qwen25_model() { [[ "$MODEL_DIR" == *Qwen2.5* ]]; }
is_devstral2_model() { [[ "$MODEL_DIR" == *Devstral-Small-2* ]]; }
is_ministral3_model() { [[ "$MODEL_DIR" == *Ministral-3* ]]; }
is_gpt_oss() { [[ "$MODEL_DIR" == *gpt-oss* ]]; }
is_phi4() { [[ "$MODEL_DIR" == *Phi-4* ]]; }
is_glm() { [[ "$MODEL_DIR" == *GLM* ]]; }
is_gemma3() { [[ "$MODEL_DIR" == *gemma3* ]]; }

BASE_CTX_MAX=32768
BASE_CTX_DEFAULT=16536
BASE_SUPPORT_YARN=false
USE_JINJA=false
USE_CHAT_KWARGS=false

# Thinking (General)
PRESET_THINKING_GENERAL_TEMP=
PRESET_THINKING_GENERAL_TOP_P=
PRESET_THINKING_GENERAL_TOP_K=
PRESET_THINKING_GENERAL_MIN_P=
PRESET_THINKING_GENERAL_PRESENCE_PENALTY=
PRESET_THINKING_GENERAL_REPEAT_PENALTY=

# Thinking (Precise/Coding)
PRESET_THINKING_PRECISE_TEMP=
PRESET_THINKING_PRECISE_TOP_P=
PRESET_THINKING_PRECISE_TOP_K=
PRESET_THINKING_PRECISE_MIN_P=
PRESET_THINKING_PRECISE_PRESENCE_PENALTY=
PRESET_THINKING_PRECISE_REPEAT_PENALTY=

# Instruct (General)
PRESET_INSTRUCT_GENERAL_TEMP=
PRESET_INSTRUCT_GENERAL_TOP_P=
PRESET_INSTRUCT_GENERAL_TOP_K=
PRESET_INSTRUCT_GENERAL_MIN_P=
PRESET_INSTRUCT_GENERAL_PRESENCE_PENALTY=
PRESET_INSTRUCT_GENERAL_REPEAT_PENALTY=

# Instruct (Reasoning)
PRESET_INSTRUCT_PRECISE_TEMP=
PRESET_INSTRUCT_PRECISE_TOP_P=
PRESET_INSTRUCT_PRECISE_TOP_K=
PRESET_INSTRUCT_PRECISE_MIN_P=
PRESET_INSTRUCT_PRECISE_PRESENCE_PENALTY=
PRESET_INSTRUCT_PRECISE_REPEAT_PENALTY=

# Set the model-specific limits
if   is_qwen35_model; then
    BASE_CTX_MAX=262144
    BASE_SUPPORT_YARN=true
    USE_CHAT_KWARGS=true
    USE_JINJA=true

    # Default context sizes optimized for 16GB VRAM KV cache fit
    if   [[ "$MODEL" == *35B* ]]; then
        BASE_CTX_DEFAULT="65536"
    elif [[ "$MODEL" == *27B* ]]; then
        BASE_CTX_DEFAULT="49152"
    else
        BASE_CTX_DEFAULT=$(( BASE_CTX_MAX / 2 ))
    fi
    
    # Thinking (General)
    PRESET_THINKING_GENERAL_TEMP=1.0
    PRESET_THINKING_GENERAL_TOP_P=0.95
    PRESET_THINKING_GENERAL_TOP_K=20
    PRESET_THINKING_GENERAL_MIN_P=0.0
    PRESET_THINKING_GENERAL_PRESENCE_PENALTY=1.5
    PRESET_THINKING_GENERAL_REPEAT_PENALTY=1.0

    # Thinking (Precise/Coding)
    PRESET_THINKING_PRECISE_TEMP=0.6
    PRESET_THINKING_PRECISE_TOP_P=0.95
    PRESET_THINKING_PRECISE_TOP_K=20
    PRESET_THINKING_PRECISE_MIN_P=0.0
    PRESET_THINKING_PRECISE_PRESENCE_PENALTY=1.5
    PRESET_THINKING_PRECISE_REPEAT_PENALTY=1.0

    # Instruct (General)
    PRESET_INSTRUCT_GENERAL_TEMP=0.7
    PRESET_INSTRUCT_GENERAL_TOP_P=0.8
    PRESET_INSTRUCT_GENERAL_TOP_K=20
    PRESET_INSTRUCT_GENERAL_MIN_P=0.0
    PRESET_INSTRUCT_GENERAL_PRESENCE_PENALTY=1.5
    PRESET_INSTRUCT_GENERAL_REPEAT_PENALTY=1.0

    # Instruct (Reasoning)
    PRESET_INSTRUCT_PRECISE_TEMP=1.0
    PRESET_INSTRUCT_PRECISE_TOP_P=0.95
    PRESET_INSTRUCT_PRECISE_TOP_K=20
    PRESET_INSTRUCT_PRECISE_MIN_P=0.0
    PRESET_INSTRUCT_PRECISE_PRESENCE_PENALTY=1.5
    PRESET_INSTRUCT_PRECISE_REPEAT_PENALTY=1.0
    
elif is_devstral2_model; then
    BASE_CTX_MAX=262144
    BASE_CTX_DEFAULT=$(( BASE_CTX_MAX / 2 ))
    BASE_SUPPORT_YARN=true
    USE_JINJA=true

    # Thinking (General)
    PRESET_THINKING_GENERAL_TEMP=0.15
    PRESET_THINKING_GENERAL_MIN_P=0.01

    # Thinking (Precise/Coding)
    PRESET_THINKING_PRECISE_TEMP=0.15
    PRESET_THINKING_PRECISE_MIN_P=0.01

    # Instruct (General)
    PRESET_INSTRUCT_GENERAL_TEMP=0.15
    PRESET_INSTRUCT_GENERAL_MIN_P=0.01

    # Instruct (Reasoning)
    PRESET_INSTRUCT_PRECISE_TEMP=0.15
    PRESET_INSTRUCT_PRECISE_MIN_P=0.01

elif is_ministral3_model; then
    BASE_CTX_MAX=262144
    BASE_CTX_DEFAULT=$(( BASE_CTX_MAX / 2 ))
    BASE_SUPPORT_YARN=true
    USE_JINJA=true

    # Thinking (General)
    PRESET_THINKING_GENERAL_TEMP=0.15

    # Thinking (Precise/Coding)
    PRESET_THINKING_PRECISE_TEMP=0.15

    # Instruct (General)
    PRESET_INSTRUCT_GENERAL_TEMP=0.15

    # Instruct (Reasoning)
    PRESET_INSTRUCT_PRECISE_TEMP=0.15
    PRESET_INSTRUCT_GENERAL_TOP_P=0.95

elif is_glm; then
    BASE_CTX_MAX=202752
    BASE_CTX_DEFAULT=$(( BASE_CTX_MAX / 2 ))
    BASE_SUPPORT_YARN=true

    # Thinking (General)
    PRESET_THINKING_GENERAL_TEMP=1.0
    PRESET_THINKING_GENERAL_TOP_P=0.95
    PRESET_THINKING_GENERAL_MIN_P=0.01

    # Thinking (Precise/Coding)
    PRESET_THINKING_PRECISE_TEMP=0.7
    PRESET_THINKING_PRECISE_TOP_P=1.0
    PRESET_THINKING_PRECISE_MIN_P=0.01

    # Instruct (General)
    PRESET_INSTRUCT_GENERAL_TEMP=1.0
    PRESET_INSTRUCT_GENERAL_TOP_P=0.95
    PRESET_INSTRUCT_GENERAL_MIN_P=0.01

    # Instruct (Reasoning)
    PRESET_INSTRUCT_PRECISE_TEMP=0.7
    PRESET_INSTRUCT_PRECISE_TOP_P=1.0
    PRESET_INSTRUCT_PRECISE_MIN_P=0.01

elif is_gpt_oss; then
    BASE_CTX_MAX=131072
    BASE_CTX_DEFAULT=$(( BASE_CTX_MAX / 2 ))
    BASE_SUPPORT_YARN=true

    # Thinking (General)
    PRESET_THINKING_GENERAL_TEMP=1.0
    PRESET_THINKING_GENERAL_TOP_P=1.0
    PRESET_THINKING_GENERAL_TOP_K=0
    PRESET_THINKING_GENERAL_PRESENCE_PENALTY=0
    PRESET_THINKING_GENERAL_REPEAT_PENALTY=1.15

    # Thinking (Precise/Coding)
    PRESET_THINKING_PRECISE_TEMP=1.0
    PRESET_THINKING_PRECISE_TOP_P=1.0
    PRESET_THINKING_PRECISE_TOP_K=0
    PRESET_THINKING_PRECISE_PRESENCE_PENALTY=0
    PRESET_THINKING_PRECISE_REPEAT_PENALTY=1.15

    # Instruct (General)
    PRESET_INSTRUCT_GENERAL_TEMP=1.0
    PRESET_INSTRUCT_GENERAL_TOP_P=1.0
    PRESET_INSTRUCT_GENERAL_TOP_K=0
    PRESET_INSTRUCT_GENERAL_PRESENCE_PENALTY=0
    PRESET_INSTRUCT_GENERAL_REPEAT_PENALTY=1.15

    # Instruct (Reasoning)
    PRESET_INSTRUCT_PRECISE_TEMP=1.0
    PRESET_INSTRUCT_PRECISE_TOP_P=1.0
    PRESET_INSTRUCT_PRECISE_TOP_K=0
    PRESET_INSTRUCT_PRECISE_PRESENCE_PENALTY=0
    PRESET_INSTRUCT_PRECISE_REPEAT_PENALTY=1.15

elif is_gemma3; then
    BASE_CTX_MAX=131072
    BASE_CTX_DEFAULT=$(( BASE_CTX_MAX / 2 ))
    BASE_SUPPORT_YARN=true

    # Thinking (General)
    PRESET_THINKING_GENERAL_TEMP=1.0
    PRESET_THINKING_GENERAL_TOP_P=0.95
    PRESET_THINKING_GENERAL_TOP_K=64
    PRESET_THINKING_GENERAL_MIN_P=0.0
    PRESET_THINKING_GENERAL_REPEAT_PENALTY=1.0

    # Thinking (Precise/Coding)
    PRESET_THINKING_PRECISE_TEMP=1.0
    PRESET_THINKING_PRECISE_TOP_P=0.95
    PRESET_THINKING_PRECISE_TOP_K=64
    PRESET_THINKING_PRECISE_MIN_P=0.0
    PRESET_THINKING_PRECISE_REPEAT_PENALTY=1.0

    # Instruct (General)
    PRESET_INSTRUCT_GENERAL_TEMP=1.0
    PRESET_INSTRUCT_GENERAL_TOP_P=0.95
    PRESET_INSTRUCT_GENERAL_TOP_K=64
    PRESET_INSTRUCT_GENERAL_MIN_P=0.0
    PRESET_INSTRUCT_GENERAL_REPEAT_PENALTY=1.0


    # Instruct (Reasoning)
    PRESET_INSTRUCT_PRECISE_TEMP=1.0
    PRESET_INSTRUCT_PRECISE_TOP_P=0.95
    PRESET_INSTRUCT_PRECISE_TOP_K=64
    PRESET_INSTRUCT_PRECISE_MIN_P=0.0
    PRESET_INSTRUCT_PRECISE_REPEAT_PENALTY=1.0

elif is_qwen25_model; then
    BASE_CTX_MAX=131072
    BASE_CTX_DEFAULT=$(( BASE_CTX_MAX / 2 ))
    BASE_SUPPORT_YARN=true
elif is_phi4; then
    BASE_CTX_MAX=65536
    BASE_CTX_DEFAULT=$(( BASE_CTX_MAX / 2 ))
    BASE_SUPPORT_YARN=false

    # Thinking (General)
    PRESET_THINKING_GENERAL_TEMP=1.0
    PRESET_THINKING_GENERAL_TOP_P=0.95

    # Thinking (Precise/Coding)
    PRESET_THINKING_PRECISE_TEMP=1.0
    PRESET_THINKING_PRECISE_TOP_P=0.95

    # Instruct (General)
    PRESET_INSTRUCT_GENERAL_TEMP=1.0
    PRESET_INSTRUCT_GENERAL_TOP_P=0.95

    # Instruct (Reasoning)
    PRESET_INSTRUCT_PRECISE_TEMP=1.0
    PRESET_INSTRUCT_PRECISE_TOP_P=0.95

else
    BASE_CTX_MAX=32768
    BASE_CTX_DEFAULT=$(( BASE_CTX_MAX / 2 ))
    BASE_SUPPORT_YARN=false
fi

# Build unified menu with YARN indicators and fixed context sizes
CTX_OPTIONS="Keep default ($BASE_CTX_DEFAULT)\nUse maximum ($BASE_CTX_MAX)"

# Add fixed context size options (4K to 256K) if less than max
for FIXED_CTX in 4096 8192 16384 32768 65536 131072 196608 262144; do
    if [[ "$FIXED_CTX" -le "$BASE_CTX_MAX" ]]; then
        case $FIXED_CTX in
            4096) CTX_LABEL="4K" ;;
            8192) CTX_LABEL="8K" ;;
            16384) CTX_LABEL="16K" ;;
            32768) CTX_LABEL="32K" ;;
            65536) CTX_LABEL="64K" ;;
            131072) CTX_LABEL="128K" ;;
            196608) CTX_LABEL="192K" ;;
            262144) CTX_LABEL="256K" ;;
        esac
        CTX_OPTIONS+="\n$CTX_LABEL ($FIXED_CTX)"
    fi
done

# Add extended context sizes with YaRN if model supports YaRN
if [[ "$BASE_SUPPORT_YARN" == true ]]; then
    for MULT in 2 4; do
        FIXED_CTX=$(( BASE_CTX_MAX * MULT ))
        case $MULT in
            2) CTX_LABEL="2x YARN" ;;
            4) CTX_LABEL="4x YARN" ;;
        esac
        CTX_OPTIONS+="\n$FIXED_CTX ($CTX_LABEL)"
    done
fi

CUSTOM_CTX=$(printf "$CTX_OPTIONS" | fzf --prompt="Select Context Size > ")

CTX_SIZE=
YARN_FLAGS=

if [[ "$CUSTOM_CTX" == *"Keep default"* ]]; then
    CTX_SIZE=$BASE_CTX_DEFAULT
elif [[ "$CUSTOM_CTX" == *"Use maximum"* && "$CUSTOM_CTX" != *"YaRN"* ]]; then
    CTX_SIZE=$BASE_CTX_MAX
elif [[ "$CUSTOM_CTX" == *"4K"* ]]; then
    CTX_SIZE=4096
elif [[ "$CUSTOM_CTX" == *"8K"* ]]; then
    CTX_SIZE=8192
elif [[ "$CUSTOM_CTX" == *"16K"* ]]; then
    CTX_SIZE=16384
elif [[ "$CUSTOM_CTX" == *"32K"* ]]; then
    CTX_SIZE=32768
elif [[ "$CUSTOM_CTX" == *"64K"* ]]; then
    CTX_SIZE=65536
elif [[ "$CUSTOM_CTX" == *"128K"* ]]; then
    CTX_SIZE=131072
elif [[ "$CUSTOM_CTX" == *"192K"* ]]; then
    CTX_SIZE=196608
elif [[ "$CUSTOM_CTX" == *"2x YARN"* ]]; then
    CTX_SIZE=$(( BASE_CTX_MAX * 2 ))
elif [[ "$CUSTOM_CTX" == *"4x YARN"* ]]; then
    CTX_SIZE=$(( BASE_CTX_MAX * 4 ))
fi

if [[ -n "$CTX_SIZE" && "$CTX_SIZE" -gt "$BASE_CTX_MAX" ]]; then
    YARN_SCALE=$(python3 -c "print(1.0 / (($CTX_SIZE) / $BASE_CTX_MAX))")
    YARN_FLAGS="--rope-scaling yarn --rope-freq-scale $YARN_SCALE --yarn-orig-ctx $BASE_CTX_MAX"
fi

# ----------------------------
# 3.1️⃣ Select thinking mode
# ----------------------------
MODE=$(printf "coding\nthinking\nreasoning\nfast\ndetermistic" | fzf --prompt="Select mode > ")

# Thinking (General)
PRESET_TEMP=
PRESET_TOP_P=
PRESET_TOP_K=
PRESET_MIN_P=
PRESET_PRESENCE_PENALTY=
PRESET_REPEAT_PENALTY=

case "$MODE" in
    thinking)
        PRESET_TEMP=$PRESET_THINKING_GENERAL_TEMP
        PRESET_TOP_P=$PRESET_THINKING_GENERAL_TOP_P
        PRESET_TOP_K=$PRESET_THINKING_GENERAL_TOP_K
        PRESET_MIN_P=$PRESET_THINKING_GENERAL_MIN_P
        PRESET_PRESENCE_PENALTY=$PRESET_THINKING_GENERAL_PRESENCE_PENALTY
        PRESET_REPEAT_PENALTY=$PRESET_THINKING_GENERAL_REPEAT_PENALTY

        CHAT_KWARGS='{"enable_thinking":true}'
        ;;
    coding)
        PRESET_TEMP=$PRESET_THINKING_PRECISE_TEMP
        PRESET_TOP_P=$PRESET_THINKING_PRECISE_TOP_P
        PRESET_TOP_K=$PRESET_THINKING_PRECISE_TOP_K
        PRESET_MIN_P=$PRESET_THINKING_PRECISE_MIN_P
        PRESET_PRESENCE_PENALTY=$PRESET_THINKING_PRECISE_PRESENCE_PENALTY
        PRESET_REPEAT_PENALTY=$PRESET_THINKING_PRECISE_REPEAT_PENALTY

        CHAT_KWARGS='{"enable_thinking":true}'
        ;;
     reasoning)
        PRESET_TEMP=$PRESET_INSTRUCT_GENERAL_TEMP
        PRESET_TOP_P=$PRESET_INSTRUCT_GENERAL_TOP_P
        PRESET_TOP_K=$PRESET_INSTRUCT_GENERAL_TOP_K
        PRESET_MIN_P=$PRESET_INSTRUCT_GENERAL_MIN_P
        PRESET_PRESENCE_PENALTY=$PRESET_INSTRUCT_GENERAL_PRESENCE_PENALTY
        PRESET_REPEAT_PENALTY=$PRESET_INSTRUCT_GENERAL_REPEAT_PENALTY

        CHAT_KWARGS='{"enable_thinking":false}'
        ;;
    fast)
        PRESET_TEMP=$PRESET_INSTRUCT_PRECISE_TEMP
        PRESET_TOP_P=$PRESET_INSTRUCT_PRECISE_TOP_P
        PRESET_TOP_K=$PRESET_INSTRUCT_PRECISE_TOP_K
        PRESET_MIN_P=$PRESET_INSTRUCT_PRECISE_MIN_P
        PRESET_PRESENCE_PENALTY=$PRESET_INSTRUCT_PRECISE_PRESENCE_PENALTY
        PRESET_REPEAT_PENALTY=$PRESET_INSTRUCT_PRECISE_REPEAT_PENALTY

        CHAT_KWARGS='{"enable_thinking":false}'
        ;;
    determistic)
        CHAT_KWARGS='{"enable_thinking":false}'

        PRESET_TEMP=0.0
        ;;
esac

MODEL_CONFIG=

if [[ -n "$PRESET_TEMP" ]]; then
    MODEL_CONFIG+="--temp $PRESET_TEMP "
fi

if [[ -n "$PRESET_TOP_P" ]]; then
    MODEL_CONFIG+="--top-p $PRESET_TOP_P "
fi

if [[ -n "$PRESET_TOP_K" ]]; then
    MODEL_CONFIG+="--top-k $PRESET_TOP_K "
fi

if [[ -n "$PRESET_MIN_P" ]]; then
    MODEL_CONFIG+="--min-p $PRESET_MIN_P "
fi

if [[ -n "$PRESET_PRESENCE_PENALTY" ]]; then
    MODEL_CONFIG+="--presence-penalty $PRESET_PRESENCE_PENALTY "
fi

if [[ -n "$PRESET_REPEAT_PENALTY" ]]; then
    MODEL_CONFIG+="--repeat-penalty $PRESET_REPEAT_PENALTY "
fi

if [[ "$USE_JINJA" == "true" ]]; then
    MODEL_CONFIG+="--jinja "
fi

echo "🧠 Mode: $MODE → Model config: $MODEL_CONFIG"

# ----------------------------
# 5️⃣ Agentic / server mode
# ----------------------------
AGENT_MODE="agentic"
AGENT_FLAGS="--cont-batching"
echo "🤖 Server mode: $AGENT_MODE (default) → Flags: $AGENT_FLAGS"

# ----------------------------
# 5️⃣ Check for multimodal projector
# ----------------------------
MMPROJ_FILE=$(ls "$MODELS_DIR/$MODEL_DIR"/mmproj-*.gguf 2>/dev/null | head -n1 || true)
MMPROJ_FLAGS=""
if [[ -n "$MMPROJ_FILE" ]]; then
    MMPROJ_BASENAME=$(basename "$MMPROJ_FILE")
    ENABLE_VISION=$(printf "skip\nenable vision (mmproj)" | fzf --prompt="Multimodal projector found: $MMPROJ_BASENAME > " --select-1)
    if [[ "$ENABLE_VISION" == *"enable"* ]]; then
        MMPROJ_FLAGS="--mmproj /models/$MODEL_DIR/$MMPROJ_BASENAME"
        echo "👁️ Vision enabled: $MMPROJ_BASENAME"
    else
        echo "⏭️ Vision skipped"
    fi
fi

# ----------------------------
# 6️⃣ Run Docker
# ----------------------------

CHAT_KWARGS_CLI=""
if [[ "$USE_CHAT_KWARGS" == true ]]; then
    CHAT_KWARGS_CLI="--chat-template-kwargs $CHAT_KWARGS"
fi

echo "🚀 Launching llama.cpp server..."
docker run --rm --gpus all \
    -v "$MODELS_DIR":/models \
    --network=host \
	--entrypoint /app/llama-server \
    "$LLAMA_IMAGE" \
    $LLAMA_ARGS \
    --host 0.0.0.0 --port 11433 \
    -m /models/$MODEL \
    -c $CTX_SIZE \
    $DEFAULT_BATCH \
    $MODEL_CONFIG \
    $YARN_FLAGS \
    $AGENT_FLAGS \
    $MMPROJ_FLAGS \
    $CHAT_KWARGS_CLI
