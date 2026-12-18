#!/usr/bin/bash
# Launch llama.cpp on the P104-100 with the flags this card was measured to want.
# Defaults here are not copied from a guide -- each one was benchmarked on this
# exact card (see CAPABILITIES.md).
#
#   q8_0 KV      : at 32k depth, 19.67 t/s vs 15.69 f16 -- 25% FASTER *and*
#                  smaller. On a bandwidth-bound card, quantized KV is not a
#                  memory-for-speed trade; it is a win on both axes.
#   -fa 1        : flash attention works on Pascal and is slightly faster
#                  (7B: 38.22 vs 36.35), and q8_0 KV requires it.
#   -b 512       : prefill saturates at 512 (599 -> 624 -> 624 t/s for 128/512/2048).
#   DISABLE_FUSION: llama.cpp's fused RMS-norm kernel exceeds sm_61 launch limits
#                  once n_embd is large (>=12B models crash). See upstream
#                  ggml-org/llama.cpp#34949.
#   -ngl 99      : full offload; 7936 MiB usable fits up to ~12B at Q4.
set -eu

WORK=${WORK:-/var/lib/p104-ai}
IMG=${IMG:-docker.io/nvidia/cuda:12.6.3-devel-ubuntu22.04}
MODEL=${MODEL:-Qwen2.5-7B-Instruct-Q4_K_M.gguf}
CTX=${CTX:-32768}
NGL=${NGL:-99}
BATCH=${BATCH:-512}
KV=${KV:-q8_0}            # q8_0 default; q4_0 reaches 64k+ at 13.7 t/s
PORT=${PORT:-8080}
MODE=${MODE:-server}      # server | bench | cli

exec_in_container() {
  podman run --rm -it \
    --device /dev/nvidia0 --device /dev/nvidiactl \
    --device /dev/nvidia-uvm --device /dev/nvidia-uvm-tools \
    -p "${PORT}:${PORT}" \
    -v "$WORK":/work:z "$IMG" bash -c "$1"
}

INNER=$(cat <<EOF
set -eu
export LD_LIBRARY_PATH=/work/driverlibs
# keeps >=12B models from dying in ggml_cuda_op_rms_norm_fused on sm_61
export GGML_CUDA_DISABLE_FUSION=\${GGML_CUDA_DISABLE_FUSION:-1}
cd /work/llama.cpp
BIN=build/bin/llama-${MODE}
if [ ! -x "\$BIN" ]; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq && apt-get install -y -qq cmake build-essential >/dev/null
  export LIBRARY_PATH=/work/driverlibs:/usr/local/cuda/lib64/stubs
  cmake --build build -j\$(nproc) --target llama-${MODE}
fi
exec \$BIN \\
  -m /work/models/${MODEL} \\
  -ngl ${NGL} -c ${CTX} -b ${BATCH} \\
  -fa 1 -ctk ${KV} -ctv ${KV} \\
  $( [ "$MODE" = server ] && echo "--host 0.0.0.0 --port ${PORT}" ) \\
  "\$@"
EOF
)

echo "P104 llm: mode=$MODE model=$MODEL ctx=$CTX kv=$KV batch=$BATCH"
exec_in_container "$INNER"
