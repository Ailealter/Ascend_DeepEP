#!/usr/bin/env bash
# TEMPORARY: remove before merge. Run this exact script on both EP32 nodes.
set -euo pipefail

NODE_RANK="${NODE_RANK:?set NODE_RANK to 0 on the first machine or 1 on the second machine}"
MASTER_ADDR="${MASTER_ADDR:?set MASTER_ADDR to the data-network address of the first machine}"
RUN_DIR="${RUN_DIR:?set RUN_DIR to the same shared absolute path on both nodes}"

NNODES="${NNODES:-2}"
NPROC_PER_NODE="${NPROC_PER_NODE:-16}"
MASTER_PORT="${MASTER_PORT:-29654}"
SHMEM_PORT="${SHMEM_PORT:-26733}"

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd -- "$SCRIPT_DIR/../../.." && pwd)"
cd "$ROOT"

if [[ -n "${CANN_ENV:-}" ]]; then
    # Example: CANN_ENV=/home/pkg/b070/cann-9.2.0/set_env.sh
    source "$CANN_ENV"
fi
if [[ -n "${CONDA_ENV:-}" ]]; then
    : "${CONDA_BASE:?set CONDA_BASE when CONDA_ENV is used}"
    source "$CONDA_BASE/etc/profile.d/conda.sh"
    conda activate "$CONDA_ENV"
fi

export PYTHONUNBUFFERED=1
export PYTHONPATH="$ROOT/experiments/megamoe/python${PYTHONPATH:+:$PYTHONPATH}"
export DEEPEP_MEGAMOE_BACKEND=ep32
export DEEPEP_EP32_SEQUENCE_TEST_SEED=1
export DEEPEP_SHMEM_ENDPOINT="${DEEPEP_SHMEM_ENDPOINT:-tcp://${MASTER_ADDR}:${SHMEM_PORT}}"

mkdir -p "$RUN_DIR"
exec > >(tee -a "$RUN_DIR/node${NODE_RANK}.log") 2>&1

echo "[boundary] root=$ROOT"
echo "[boundary] commit=$(git rev-parse HEAD)"
echo "[boundary] node_rank=$NODE_RANK master=$MASTER_ADDR:$MASTER_PORT shmem=$DEEPEP_SHMEM_ENDPOINT"
echo "[boundary] sequence seed hook=$DEEPEP_EP32_SEQUENCE_TEST_SEED"

CONFIG="$(mktemp "${TMPDIR:-/tmp}/ep32-boundary.XXXXXX.json")"
trap 'rm -f "$CONFIG"' EXIT
sed \
    -e 's/"warmup": 20/"warmup": 0/' \
    -e 's/"iters": 30/"iters": 4/' \
    "$ROOT/experiments/megamoe/python/deep_ep_experimental/megamoe/configs/ep32_decode.json" > "$CONFIG"

torchrun \
    --nnodes="$NNODES" \
    --nproc-per-node="$NPROC_PER_NODE" \
    --node-rank="$NODE_RANK" \
    --master-addr="$MASTER_ADDR" \
    --master-port="$MASTER_PORT" \
    -m deep_ep_experimental.megamoe.benchmark \
    --config "$CONFIG" \
    --mode perf \
    --input fp8 \
    --bs-values 96,128 \
    --output-dir "$RUN_DIR"

if [[ "$NODE_RANK" == "0" ]]; then
    echo "[boundary] resources:"
    find "$RUN_DIR" -name resources.json -print -exec cat {} \;
fi
