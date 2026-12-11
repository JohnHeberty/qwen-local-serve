#!/usr/bin/env bash
# Decisive test for the real goal (2 clients x 132k): keep the production
# topology TP=2 + DFlash2 and only raise GPU_UTIL from 0.65 to 0.90.
# If the KV pool reaches 264k tokens, 2x132k fits without PP.
set -uo pipefail

ROOT=/root/qwen3
REPO=$ROOT/qwen38-27b-rtx3090
OUT=$ROOT/testing/tp090
LOG=$OUT/server.log
PORT_TEST=18022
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
  [ -n "$SRV" ] && kill -0 "$SRV" 2>/dev/null && kill -TERM "$SRV" 2>/dev/null || true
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

bench() {
  local url=$1 label=$2 conc=$3 chars=$4 toks=$5
  python3 "$ROOT/testing/bench.py" --url "$url" --label "$label" \
    --concurrency "$conc" --prompt-chars "$chars" --max-tokens "$toks" \
    | tee "$OUT/${label}.json"
}

log "=== baseline (TP=2 + DFlash2, GPU_UTIL=0.65) ==="
bench "http://127.0.0.1:$PORT_PROD" baseline_c1 1 40000 256
bench "http://127.0.0.1:$PORT_PROD" baseline_c2 2 40000 256

log "=== stopping production ==="
systemctl stop qwen38-27b
free_gpus || { log "GPUs did not free; aborting"; exit 1; }

set -a
# shellcheck disable=SC1091
source "$ROOT/.env"
set +a
export HOST=0.0.0.0
export PORT=$PORT_TEST
export GPU_UTIL=0.90
export MAX_LEN=142080
export DFLASH_MAX_LEN=142080
# keep SPEC=dflash2 and --tensor-parallel-size 2 from .env, drop request logging
EXTRA_ARGS=${EXTRA_ARGS/--enable-log-requests --max-log-len 300/}
export EXTRA_ARGS

log "starting TP=2 test: SPEC=$SPEC GPU_UTIL=$GPU_UTIL MAX_LEN=$MAX_LEN MAX_SEQS=${MAX_SEQS:-default}"
bash "$REPO/single-user/start_qwen.sh" >"$LOG" 2>&1 &
SRV=$!
log "test server pid=$SRV, log=$LOG"

ok=0
for i in $(seq 1 300); do
  if curl -sf "$HEALTH_TEST" >/dev/null 2>&1; then ok=1; break; fi
  if ! kill -0 "$SRV" 2>/dev/null; then log "test server exited early"; break; fi
  sleep 2
done
if [ "$ok" != 1 ]; then
  log "FAILED to boot TP=2 @0.90"
  tail -n 100 "$LOG" | tee -a "$OUT/run.log"
  exit 1
fi
log "TP=2 @0.90 healthy"

grep -aE "GPU KV cache size|Available KV cache memory|Maximum concurrency|Free memory on device" "$LOG" | tail -n 20 | tee "$OUT/tp_boot.txt"
{ echo "### idle"; gpu; } | tee "$OUT/tp_gpu_idle.txt"

log "=== warmup ==="
python3 "$ROOT/testing/bench.py" --url "http://127.0.0.1:$PORT_TEST" \
  --label tp_warmup --concurrency 1 --prompt-chars 2000 --max-tokens 32 \
  >"$OUT/tp_warmup.json" 2>&1 || true

log "=== load with GPU sampling ==="
( for _ in $(seq 1 120); do echo "$(date +%s) $(gpu | tr '\n' '|')"; sleep 1; done ) \
  >"$OUT/tp_gpu_load.txt" &
SAMPLER=$!
bench "http://127.0.0.1:$PORT_TEST" tp_c1 1 40000 256
bench "http://127.0.0.1:$PORT_TEST" tp_c2 2 40000 256
kill "$SAMPLER" 2>/dev/null || true
wait "$SAMPLER" 2>/dev/null || true

log "=== stopping TP test ==="
kill -TERM "$SRV" 2>/dev/null || true
for _ in $(seq 1 30); do kill -0 "$SRV" 2>/dev/null || break; sleep 1; done
pkill -9 -f "vllm serve .*--port $PORT_TEST" 2>/dev/null || true
SRV=""
free_gpus || log "WARNING: GPUs still busy before restore"
restore
log "=== done ==="
