#!/usr/bin/env bash
# A/B test: current TP=2 + DFlash2 (prod, port 18020) vs PP=2 with an
# asymmetric layer split (test, port 18021).
#
# The test instance runs the SAME W4A16 base model with SPEC=off, because
# docs/multi-gpu.md records that PP + MTP/DFlash breaks. VLLM_PP_LAYER_PARTITION
# puts 48/64 layers on GPU0 (the cool card) and 16/64 on GPU1 (the hot,
# power-capped card).
#
# Production is stopped for the duration and restored by the EXIT trap.
set -uo pipefail

ROOT=/root/qwen3
REPO=$ROOT/qwen38-27b-rtx3090
OUT=$ROOT/testing/pp48-16
LOG=$OUT/server.log
PORT_TEST=18021
PORT_PROD=18020
HEALTH_TEST=http://127.0.0.1:$PORT_TEST/health
HEALTH_PROD=http://127.0.0.1:$PORT_PROD/health
SRV=""
RESTORED=0

mkdir -p "$OUT"
: > "$OUT/run.log"

log() { echo "[$(date +%H:%M:%S)] $*" | tee -a "$OUT/run.log"; }
gpu() {
  nvidia-smi --query-gpu=index,temperature.gpu,power.draw,power.limit,clocks.sm,utilization.gpu,memory.used,fan.speed \
    --format=csv,noheader,nounits
}

free_gpus() {
  local i m
  for i in $(seq 1 90); do
    m=$(nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits | tr -d ' ' | sort -nr | head -1)
    [ -n "$m" ] && [ "$m" -lt 1200 ] && return 0
    sleep 2
  done
  return 1
}

restore() {
  [ "$RESTORED" = 1 ] && return
  RESTORED=1
  log "restoring production..."
  if [ -n "$SRV" ] && kill -0 "$SRV" 2>/dev/null; then
    kill -TERM "$SRV" 2>/dev/null || true
  fi
  pkill -f "vllm serve .*--port $PORT_TEST" 2>/dev/null || true
  sleep 3
  pkill -9 -f "vllm serve .*--port $PORT_TEST" 2>/dev/null || true
  free_gpus || log "WARNING: GPUs still busy before prod restart"
  systemctl start qwen38-27b || log "ERROR: systemctl start qwen38-27b failed"
  for i in $(seq 1 180); do
    if curl -sf "$HEALTH_PROD" >/dev/null 2>&1; then
      log "production healthy again on $PORT_PROD"
      return
    fi
    sleep 2
  done
  log "WARNING: production not healthy after 360s"
}
trap restore EXIT INT TERM

start_test() {
  set -a
  # shellcheck disable=SC1091
  source "$ROOT/.env"
  set +a

  export HOST=0.0.0.0
  export PORT=$PORT_TEST
  export SPEC=off
  export MAX_LEN=142080
  export GPU_UTIL=0.90
  export MAX_SEQS=4
  export VLLM_PP_LAYER_PARTITION=48,16
  export EXTRA_ARGS='--pipeline-parallel-size 2 --distributed-executor-backend mp --default-chat-template-kwargs {"reasoning_effort":"medium","enable_thinking":true,"preserve_thinking":false} --reasoning-effort-map {"high":"xhigh","max":"xhigh","minimal":"low"} --override-generation-config {"presence_penalty":1.0}'

  # Not used by SPEC=off, and stale values would only confuse the boot.
  unset DFLASH_TOKENS DFLASH_MAX_LEN KV_MEM DYNAMIC_K LSA

  log "starting PP test: SPEC=$SPEC MAX_LEN=$MAX_LEN GPU_UTIL=$GPU_UTIL MAX_SEQS=$MAX_SEQS partition=$VLLM_PP_LAYER_PARTITION"
  bash "$REPO/single-user/start_qwen.sh" >"$LOG" 2>&1 &
  SRV=$!
  log "test server pid=$SRV, log=$LOG"
}

wait_health() {
  local url=$1 secs=$2 pid=${3:-}
  local i
  for i in $(seq 1 "$secs"); do
    if curl -sf "$url" >/dev/null 2>&1; then
      return 0
    fi
    if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then
      log "test server exited before becoming healthy"
      return 1
    fi
    sleep 2
  done
  return 1
}

bench() {
  local url=$1 label=$2 conc=$3 chars=$4 toks=$5
  python3 "$ROOT/testing/bench.py" --url "$url" --label "$label" \
    --concurrency "$conc" --prompt-chars "$chars" --max-tokens "$toks" \
    | tee "$OUT/${label}.json"
}

# ---------------------------------------------------------------- baseline
log "=== baseline (production TP=2 + DFlash2) ==="
{
  echo "### baseline idle $(date -Is)"
  gpu
} | tee "$OUT/baseline_gpu_idle.txt"

bench "http://127.0.0.1:$PORT_PROD" baseline_c1 1 40000 256
bench "http://127.0.0.1:$PORT_PROD" baseline_c2 2 40000 256

# ---------------------------------------------------------------- swap
log "=== stopping production ==="
systemctl stop qwen38-27b
free_gpus || { log "GPUs did not free; aborting"; exit 1; }

start_test
if ! wait_health "$HEALTH_TEST" 300 "$SRV"; then
  log "FAILED to boot PP test"
  tail -n 80 "$LOG" | tee -a "$OUT/run.log"
  exit 1
fi
log "PP test healthy"

{
  echo "### pp boot markers"
  grep -aE "GPU KV cache size|Available KV cache memory|Maximum concurrency|pipeline|PP|Pipeline" "$LOG" | tail -n 40
} | tee "$OUT/pp_boot.txt"

{
  echo "### pp idle $(date -Is)"
  gpu
} | tee "$OUT/pp_gpu_idle.txt"

# ---------------------------------------------------------------- load
log "=== PP warmup ==="
python3 "$ROOT/testing/bench.py" --url "http://127.0.0.1:$PORT_TEST" \
  --label pp_warmup --concurrency 1 --prompt-chars 2000 --max-tokens 32 \
  >"$OUT/pp_warmup.json" 2>&1 || true

log "=== PP load: sampling GPU every 1s ==="
( for _ in $(seq 1 120); do
    echo "$(date +%s) $(gpu | tr '\n' '|')"
    sleep 1
  done ) >"$OUT/pp_gpu_load.txt" &
SAMPLER=$!

bench "http://127.0.0.1:$PORT_TEST" pp_c1 1 40000 256
bench "http://127.0.0.1:$PORT_TEST" pp_c2 2 40000 256
kill "$SAMPLER" 2>/dev/null || true
wait "$SAMPLER" 2>/dev/null || true

# ---------------------------------------------------------------- restore
log "=== stopping PP test ==="
if [ -n "$SRV" ]; then
  kill -TERM "$SRV" 2>/dev/null || true
  for _ in $(seq 1 30); do kill -0 "$SRV" 2>/dev/null || break; sleep 1; done
fi
pkill -9 -f "vllm serve .*--port $PORT_TEST" 2>/dev/null || true
SRV=""
free_gpus || log "WARNING: GPUs still busy before restore"
restore

log "=== done; see $OUT ==="
