#!/usr/bin/env bash

# 🎯 Slick llama.cpp launcher for GGUF models on CUDA
# Select image, model, thinking mode, agentic mode, and automatically compute ctx size.

set -eu pipefail
shopt -s nullglob

# ----------------------------
# Dependency & Environment Check
# ----------------------------
command -v bc >/dev/null 2>&1 || { echo "❌ Error: 'bc' is required but not installed."; exit 1; }
command -v fzf >/dev/null 2>&1 || { echo "❌ Error: 'fzf' is required but not installed."; exit 1; }
command -v nvidia-smi >/dev/null 2>&1 || { echo "❌ Warning: 'nvidia-smi' not found. GPU VRAM detection may fail."; }

MODELS_DIR="${HOME}/ggufs"
DEFAULT_BATCH=
LLAMA_ARGS=""

# ----------------------------
# 1️⃣ Select Docker image
# ----------------------------
LLAMA_IMAGE=$(docker images --format "{{.Repository}}:{{.Tag}}" \
    | grep -i llama \
    | fzf --prompt="Select llama image > " || true)
if [[ -z "$LLAMA_IMAGE" ]]; then
    echo "❌ No valid llama.cpp Docker image found"
    exit 1
fi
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

# Group multi-file models and select quantization (excluding mmproj files)
declare -a MODEL_FILES=()
declare -A MODEL_GROUPS=()

for file in "$MODELS_DIR/$MODEL_DIR"/*.gguf; do
    [[ -f "$file" ]] || continue
    basename=$(basename "$file")
    
    # Skip mmproj files
    [[ "$basename" == mmproj-* ]] && continue
    
    # Extract base name for split models (e.g., "model-00001-of-00002.gguf" → "model")
    if [[ "$basename" =~ ^(.+)-[0-9]{5}-of-[0-9]{5}\.gguf$ ]]; then
        base="${BASH_REMATCH[1]}"
    else
        base="$basename"
    fi
    
    # Append to group
    if [[ -n "${MODEL_GROUPS[$base]:-}" ]]; then
        MODEL_GROUPS[$base]+=",$file"
    else
        MODEL_GROUPS[$base]="$file"
        MODEL_FILES+=("$base")
    fi
done

if [[ ${#MODEL_FILES[@]} -eq 0 ]]; then
    echo "❌ No GGUF files found in $MODELS_DIR/$MODEL_DIR"
    exit 1
fi

# Show grouped models (with split indicator)
declare -a DISPLAY_NAMES=()
for base in "${MODEL_FILES[@]}"; do
    files="${MODEL_GROUPS[$base]}"
    file_count=$(echo "$files" | tr ',' '\n' | wc -l)
    if [[ $file_count -gt 1 ]]; then
        DISPLAY_NAMES+=("$base (${file_count} parts)")
    else
        DISPLAY_NAMES+=("$base")
    fi
done

SELECTED_BASE=$(printf '%s\n' "${DISPLAY_NAMES[@]}" | fzf --prompt="Select quantization > ")
if [[ -z "$SELECTED_BASE" ]]; then
    echo "❌ No selection made"
    exit 1
fi

# Get the first file (llama.cpp uses the first part to load all)
GGUF_FILE=$(echo "${MODEL_GROUPS[$SELECTED_BASE]}" | cut -d',' -f1)
GGUF_BASENAME=$(basename "$GGUF_FILE")
if [[ "$GGUF_BASENAME" =~ ^(.+)-[0-9]{5}-of-[0-9]{5}\.gguf$ ]]; then
    GGUF_BASENAME="${BASH_REMATCH[1]}.gguf"
fi

MODEL="$MODEL_DIR/$GGUF_BASENAME"
echo "✅ Selected model: $MODEL in directory $MODEL_DIR"

# ----------------------------
# 3️⃣ Compute Dynamic Batch Size & KV Cache Mode
# ----------------------------
# Più il modello è grande, più riduciamo il batch per salvare VRAM
if [[ "$MODEL" == *9B* ]]; then
    BATCH_ARGS="-b 4096 -ub 1024"
elif [[ "$MODEL" == *14B* ]] || [[ "$MODEL" == *24B* ]]; then
    BATCH_ARGS="-b 2048 -ub 1024"
elif [[ "$MODEL" == *27B* ]] || [[ "$MODEL" == *32B* ]]; then
    BATCH_ARGS="-b 2048 -ub 512"
else
    BATCH_ARGS="-b 2048 -ub 2048"
fi

BATCH_BASE="-np 1 $BATCH_ARGS -fa on --fit on --fit-target 768"

KV_CACHE_MODE=$(printf "q4\nq8\ndefault" | fzf --prompt="Select KV Cache Mode > ")
if [[ -z "$KV_CACHE_MODE" ]]; then
    echo "❌ No selection made for KV Cache Mode"
    exit 1
fi

CACHE_ARGS=""
if   [[ "$KV_CACHE_MODE" == "q4" ]]; then
    CACHE_ARGS="--cache-type-k q4_0 --cache-type-v q4_0"
elif [[ "$KV_CACHE_MODE" == "q8" ]]; then
    CACHE_ARGS="--cache-type-k q8_0 --cache-type-v q8_0"
fi

if [[ -n "$CACHE_ARGS" ]]; then
    DEFAULT_BATCH="$BATCH_BASE $CACHE_ARGS"
else
    DEFAULT_BATCH="$BATCH_BASE"
fi

# ----------------------------
# 4️⃣ Compute context size & YaRN Selection
# ----------------------------
get_vram_mb() {
    nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits | head -n1
}

VRAM=$(get_vram_mb)
echo "💾 GPU VRAM: ${VRAM} MB"

# Detect model family
is_qwen36_model() { [[ "$MODEL_DIR" == *Qwen3.6* ]]; }
is_qwen35_model() { [[ "$MODEL_DIR" == *Qwen3.5* ]]; }
is_qwen25_model() { [[ "$MODEL_DIR" == *Qwen2.5* ]]; }
is_devstral2_model() { [[ "$MODEL_DIR" == *Devstral-Small-2* ]]; }
is_ministral3_model() { [[ "$MODEL_DIR" == *Ministral-3* ]]; }
is_gpt_oss() { [[ "$MODEL_DIR" == *gpt-oss* ]]; }
is_phi4() { [[ "$MODEL_DIR" == *Phi-4* ]]; }
is_glm() { [[ "$MODEL_DIR" == *GLM* ]]; }
is_gemma3() { [[ "$MODEL_DIR" == *gemma3* ]]; }
is_gemma4() { [[ "$MODEL_DIR" == *gemma-4* ]]; }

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

# Qwen3.5 Architecture Constants (Hybrid SSM/Attention)
# Only Gated Attention layers contribute to KV cache; DeltaNet layers have fixed state
QWEN35_9B_ATTN_LAYERS=8
QWEN35_9B_KV_HEADS=4
QWEN35_9B_HEAD_DIM=256

QWEN35_27B_ATTN_LAYERS=48
QWEN35_27B_KV_HEADS=8
QWEN35_27B_HEAD_DIM=128

QWEN35_35B_ATTN_LAYERS=64
QWEN35_35B_KV_HEADS=8
QWEN35_35B_HEAD_DIM=128

compute_qwen35_9b_ctx() {
    local model_path="$1"
    local cache_mode="$2"
    _compute_qwen35_ctx "$model_path" "$cache_mode" \
        "$QWEN35_9B_ATTN_LAYERS" "$QWEN35_9B_KV_HEADS" "$QWEN35_9B_HEAD_DIM"
}

compute_qwen35_27b_ctx() {
    local model_path="$1"
    local cache_mode="$2"
    _compute_qwen35_ctx "$model_path" "$cache_mode" \
        "$QWEN35_27B_ATTN_LAYERS" "$QWEN35_27B_KV_HEADS" "$QWEN35_27B_HEAD_DIM"
}

compute_qwen35_35b_ctx() {
    local model_path="$1"
    local cache_mode="$2"
    echo "WARNING: 35B architecture unverified, verify with llama-gguf-dump" >&2
    _compute_qwen35_ctx "$model_path" "$cache_mode" \
        "$QWEN35_35B_ATTN_LAYERS" "$QWEN35_35B_KV_HEADS" "$QWEN35_35B_HEAD_DIM"
}

_qwen35_debug() { [[ -n "${DEBUG:-}" ]] && echo "  $*" >&2; }

_compute_qwen35_ctx() {
    local model_path="$1"
    local cache_mode="$2"
    local attn_layers="$3"
    local kv_heads="$4"
    local head_dim="$5"
    local reserve_mb=512

    # Use FREE VRAM, not total (CUDA context/driver/display consume ~1-2 GB)
    local total_vram_mb
    total_vram_mb=$(nvidia-smi --query-gpu=memory.free --format=csv,noheader,nounits | head -1)

    _qwen35_debug "=== Qwen3.5 KV Cache Computation ==="
    _qwen35_debug "  attn_layers: $attn_layers, kv_heads: $kv_heads, head_dim: $head_dim"
    _qwen35_debug "  cache_mode: $cache_mode"
    _qwen35_debug "  free_vram_mb: $total_vram_mb"

    # --- Validate architecture constants ---
    if [[ -z "$attn_layers" || -z "$kv_heads" || -z "$head_dim" || \
          "$attn_layers" -eq 0 || "$kv_heads" -eq 0 || "$head_dim" -eq 0 ]]; then
        echo "ERROR: invalid architecture constants (attn=$attn_layers kv=$kv_heads dim=$head_dim)" >&2
        echo "4096"; return 1
    fi

    local raw_size_mb
    raw_size_mb=$(stat -c%s "$model_path" 2>/dev/null | awk '{printf "%.0f", $1/1048576}' || echo "0")

    local overhead
    case "$model_path" in
        *Q8_0*)  overhead=1.06 ;;
        *Q6_K*)  overhead=0.95 ;;
        *Q5_K*)  overhead=0.92 ;;
        *Q4_K*)  overhead=0.90 ;;
        *Q3_K*)  overhead=0.85 ;;   # increased to account for actual VRAM usage
        *Q2_K*)  overhead=0.82 ;;
        *)       overhead=0.95 ;;
    esac

    local model_vram_mb
    model_vram_mb=$(echo "$raw_size_mb * $overhead" | bc)
    _qwen35_debug "  raw_size_mb: $raw_size_mb"
    _qwen35_debug "  model_vram_mb (with ${overhead}x overhead): $model_vram_mb"

    local bpe
    case "$cache_mode" in
        fp16)           bpe=2.0000 ;;
        q8_0)           bpe=1.0625 ;;
        q4_0|iq4_nl)    bpe=0.5625 ;;
        mixed_q8k_q4v)  bpe=0.8125 ;;
        *)              bpe=0.5625 ;;
    esac
    _qwen35_debug "  bpe: $bpe"

    local kv_factor
    kv_factor=$(echo "2 * $attn_layers * $kv_heads * $head_dim * $bpe" | bc)
    _qwen35_debug "  kv_factor (bytes/token): $kv_factor"

    local avail_vram_mb
    avail_vram_mb=$(echo "$total_vram_mb - $model_vram_mb - $reserve_mb" | bc)

    if (( $(echo "$avail_vram_mb <= 0" | bc -l) )); then
        _qwen35_debug "  WARNING: model does not fit, returning minimal context"
        echo "4096"; return
    fi

    local avail_bytes
    avail_bytes=$(echo "$avail_vram_mb * 1048576" | bc)
    _qwen35_debug "  avail_vram_mb for KV: $avail_vram_mb"
    _qwen35_debug "  avail_bytes: $avail_bytes"

    local opt_ctx
    opt_ctx=$(echo "$avail_bytes / $kv_factor * 0.95" | bc | awk '{printf "%.0f", $1}')
    _qwen35_debug "  computed opt_ctx: $opt_ctx"

    if [[ -z "$opt_ctx" ]] || ! [[ "$opt_ctx" =~ ^[0-9]+$ ]]; then
        _qwen35_debug "  ERROR: invalid ctx result, using 4096"
        echo "4096"; return
    fi

    # --- Clamp to architectural limit ---
    local native_max=262144
    if (( opt_ctx > native_max )); then
        _qwen35_debug "  clamping $opt_ctx → $native_max (architectural limit)"
        opt_ctx=$native_max
    fi

    echo "$opt_ctx"
}


# Set the model-specific limits
if   is_qwen35_model || is_qwen36_model; then
    BASE_CTX_MAX=262144
    BASE_SUPPORT_YARN=true
    USE_CHAT_KWARGS=true
    USE_JINJA=true

    cache_mode="${KV_CACHE_MODE:-q4}"

    if [[ "$MODEL" == *"9B"* ]]; then
        BASE_CTX_DEFAULT=$(compute_qwen35_9b_ctx "$MODELS_DIR/$MODEL" "$cache_mode")
    elif [[ "$MODEL" == *"27B"* ]] || [[ "$MODEL" == *"24B"* ]]; then
        BASE_CTX_DEFAULT=$(compute_qwen35_27b_ctx "$MODELS_DIR/$MODEL" "$cache_mode")
    elif [[ "$MODEL" == *"35B"* ]]; then
        BASE_CTX_DEFAULT=$(compute_qwen35_35b_ctx "$MODELS_DIR/$MODEL" "$cache_mode")
    else
        BASE_CTX_DEFAULT=$(compute_qwen35_9b_ctx "$MODELS_DIR/$MODEL" "$cache_mode")
    fi
    
    # Cap at model's native maximum context length
    if [[ "$BASE_CTX_DEFAULT" -gt "$BASE_CTX_MAX" ]]; then
        BASE_CTX_DEFAULT=$BASE_CTX_MAX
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

elif is_gemma4; then
    if [[ "$MODEL_DIR" == *E2B* ]] || [[ "$MODEL_DIR" == *E4B* ]]; then
        BASE_CTX_MAX=131072
    else
        BASE_CTX_MAX=262144
    fi
    BASE_CTX_DEFAULT=$(( BASE_CTX_MAX / 2 ))
    BASE_SUPPORT_YARN=true
    USE_CHAT_KWARGS=true
    USE_JINJA=true

    # Thinking (General)
    PRESET_THINKING_GENERAL_TEMP=1.0
    PRESET_THINKING_GENERAL_TOP_P=0.95
    PRESET_THINKING_GENERAL_TOP_K=64
    PRESET_THINKING_GENERAL_MIN_P=0.01
    PRESET_THINKING_GENERAL_REPEAT_PENALTY=1.0

    # Thinking (Precise/Coding)
    PRESET_THINKING_PRECISE_TEMP=0.2
    PRESET_THINKING_PRECISE_TOP_P=0.90
    PRESET_THINKING_PRECISE_TOP_K=64
    PRESET_THINKING_PRECISE_MIN_P=0.1
    PRESET_THINKING_PRECISE_REPEAT_PENALTY=1.05

    # Instruct (General)
    PRESET_INSTRUCT_GENERAL_TEMP=1.0
    PRESET_INSTRUCT_GENERAL_TOP_P=0.95
    PRESET_INSTRUCT_GENERAL_TOP_K=64
    PRESET_INSTRUCT_GENERAL_MIN_P=0.01
    PRESET_INSTRUCT_GENERAL_REPEAT_PENALTY=1.0

    # Instruct (Reasoning)
    PRESET_INSTRUCT_PRECISE_TEMP=1.0
    PRESET_INSTRUCT_PRECISE_TOP_P=0.95
    PRESET_INSTRUCT_PRECISE_TOP_K=64
    PRESET_INSTRUCT_PRECISE_MIN_P=0.01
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
elif [[ "$CUSTOM_CTX" == *"192K"* ]]; then
    CTX_SIZE=196608
elif [[ "$CUSTOM_CTX" == *"128K"* ]]; then
    CTX_SIZE=131072
elif [[ "$CUSTOM_CTX" == *"64K"* ]]; then
    CTX_SIZE=65536
elif [[ "$CUSTOM_CTX" == *"32K"* ]]; then
    CTX_SIZE=32768
elif [[ "$CUSTOM_CTX" == *"16K"* ]]; then
    CTX_SIZE=16384
elif [[ "$CUSTOM_CTX" == *"8K"* ]]; then
    CTX_SIZE=8192
elif [[ "$CUSTOM_CTX" == *"4K"* ]]; then
    CTX_SIZE=4096
elif [[ "$CUSTOM_CTX" == *"2x YARN"* ]]; then
    CTX_SIZE=$(( BASE_CTX_MAX * 2 ))
elif [[ "$CUSTOM_CTX" == *"4x YARN"* ]]; then
    CTX_SIZE=$(( BASE_CTX_MAX * 4 ))
fi

echo "💾 Context length: ${CTX_SIZE} tokens"

if [[ -n "$CTX_SIZE" && "$CTX_SIZE" -gt "$BASE_CTX_MAX" ]]; then
    YARN_SCALE=$(python3 -c "print(1.0 / (($CTX_SIZE) / $BASE_CTX_MAX))")
    YARN_FLAGS="--rope-scaling yarn --rope-freq-scale $YARN_SCALE --yarn-orig-ctx $BASE_CTX_MAX"
fi

# ----------------------------
# 5️⃣ Select interaction mode
# ----------------------------
INTERACTION_MODE=$(printf "coding\nthinking\nreasoning\nfast\ndeterministic" | fzf --prompt="Select mode > ")
if [[ -z "$INTERACTION_MODE" ]]; then
    echo "❌ No selection made for interaction mode"
    exit 1
fi

# Thinking (General)
PRESET_TEMP=
PRESET_TOP_P=
PRESET_TOP_K=
PRESET_MIN_P=
PRESET_PRESENCE_PENALTY=
PRESET_REPEAT_PENALTY=

case "$INTERACTION_MODE" in
    thinking)
        PRESET_TEMP=$PRESET_THINKING_GENERAL_TEMP
        PRESET_TOP_P=$PRESET_THINKING_GENERAL_TOP_P
        PRESET_TOP_K=$PRESET_THINKING_GENERAL_TOP_K
        PRESET_MIN_P=$PRESET_THINKING_GENERAL_MIN_P
        PRESET_PRESENCE_PENALTY=$PRESET_THINKING_GENERAL_PRESENCE_PENALTY
        PRESET_REPEAT_PENALTY=$PRESET_THINKING_GENERAL_REPEAT_PENALTY

        if is_qwen36_model; then
            CHAT_KWARGS='{"preserve_thinking":true}'
        else
            CHAT_KWARGS='{"enable_thinking":true}'
        fi
        ;;
    coding)
        PRESET_TEMP=$PRESET_THINKING_PRECISE_TEMP
        PRESET_TOP_P=$PRESET_THINKING_PRECISE_TOP_P
        PRESET_TOP_K=$PRESET_THINKING_PRECISE_TOP_K
        PRESET_MIN_P=$PRESET_THINKING_PRECISE_MIN_P
        PRESET_PRESENCE_PENALTY=$PRESET_THINKING_PRECISE_PRESENCE_PENALTY
        PRESET_REPEAT_PENALTY=$PRESET_THINKING_PRECISE_REPEAT_PENALTY

        if is_qwen36_model; then
            CHAT_KWARGS='{"preserve_thinking":true}'
        else
            CHAT_KWARGS='{"enable_thinking":true}'
        fi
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
    deterministic)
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

echo "🧠 Mode: $INTERACTION_MODE → Model config: $MODEL_CONFIG"

# ----------------------------
# 6️⃣ Agentic / server mode
# ----------------------------
AGENT_MODE="agentic"
AGENT_FLAGS="--cont-batching"
echo "🤖 Server mode: $AGENT_MODE (default) → Flags: $AGENT_FLAGS"

# ----------------------------
# 7️⃣ Check for multimodal projector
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
# 8️⃣ Run Docker
# ----------------------------

CHAT_KWARGS_CLI=""
if [[ "$USE_CHAT_KWARGS" == true ]]; then
    CHAT_KWARGS_CLI="--chat-template-kwargs $CHAT_KWARGS"
fi

echo "🚀 Launching llama.cpp server..."

# Build command array for safe argument handling
CMD=(
    docker run --rm --gpus all
    -v "$MODELS_DIR":/models
    --network=host
    --entrypoint /app/llama-server
    "$LLAMA_IMAGE"
)

# Add custom LLAMA_ARGS if provided
if [[ -n "$LLAMA_ARGS" ]]; then
    read -ra EXTRA_ARGS <<< "$LLAMA_ARGS"
    CMD+=("${EXTRA_ARGS[@]}")
fi

CMD+=(
    --host 0.0.0.0 --port 11434
    -m "/models/$MODEL"
    -c "$CTX_SIZE"
    $DEFAULT_BATCH
    $YARN_FLAGS
    $AGENT_FLAGS
    $MMPROJ_FLAGS
    $CHAT_KWARGS_CLI
)

# Add model config flags (handle spaces safely)
if [[ -n "$MODEL_CONFIG" ]]; then
    read -ra CONFIG_ARGS <<< "$MODEL_CONFIG"
    CMD+=("${CONFIG_ARGS[@]}")
fi

# Print command for verification before execution
echo "📋 Command preview:"
echo "  $(printf '%s ' "${CMD[@]}")"

# Execute with filtered output (memory fitting + speed metrics only)
# Set DEBUG=1 to see full output
if [[ -n "${DEBUG:-}" ]]; then
    exec "${CMD[@]}"
else
    exec "${CMD[@]}" 2>&1 | grep -E "llama_params_fit_impl|load_tensors.*buffer|KV buffer|RS buffer|compute buffer|eval time|tokens per second|progress"
fi
