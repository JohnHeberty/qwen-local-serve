#!/usr/bin/env bash
# Boot do Qwen4-35B-A3B no vLLM (>= 0.36.0) — MTP nativo, TP=2, Ampere sm_86.
#
# Uso:
#   set -a; source env-examples/2xGPU/qwen4-35b-mtp-tp2/.env; set +a
#   scripts/start_qwen4.sh
#
# NAO roda em producao sem parar o modelo atual (porta/servidor em conflito).
set -euo pipefail

: "${TARGET_MODEL:?defina TARGET_MODEL (ex.: models/Qwen4-35B-A3B-int4-AutoRound)}"
: "${SERVED_NAME:=qwen4-35b}"
: "${HOST:=0.0.0.0}"
: "${PORT:=18020}"
: "${MAX_MODEL_LEN:=200000}"
: "${GPU_MEMORY_UTILIZATION:=0.90}"
: "${MAX_NUM_SEQS:=16}"
: "${MAX_NUM_BATCHED_TOKENS:=8192}"
: "${KV_CACHE_DTYPE:=auto}"
: "${INDEXER_KV_DTYPE:=bf16}"
: "${DEFAULT_CHAT_TEMPLATE_KWARGS:={\"enable_thinking\":true,\"reasoning_effort\":\"medium\",\"preserve_thinking\":false}}"
: "${GENERATION_CONFIG:={\"temperature\":0.6,\"top_p\":0.95,\"top_k\":20,\"min_p\":0.0,\"repetition_penalty\":1.0}}"

VLLM_BIN="${VLLM_BIN:-vllm}"

# Ampere sm_86: nvfp4 de KV e fp8 no indexer NAO compilam (Issue #71952) — auto/bf16.
# MTP nativo substitui o DFlash2: 3 drafts/step, ~2.25-2.4 acceptance.
exec "$VLLM_BIN" serve "$TARGET_MODEL" \
  --served-model-name "$SERVED_NAME" \
  --host "$HOST" \
  --port "$PORT" \
  --tensor-parallel-size 2 \
  --max-model-len "$MAX_MODEL_LEN" \
  --gpu-memory-utilization "$GPU_MEMORY_UTILIZATION" \
  --max-num-seqs "$MAX_NUM_SEQS" \
  --max-num-batched-tokens "$MAX_NUM_BATCHED_TOKENS" \
  --kv-cache-dtype "$KV_CACHE_DTYPE" \
  --attention-config.indexer_kv_dtype "$INDEXER_KV_DTYPE" \
  --speculative-config '{"method":"mtp","num_speculative_tokens":3}' \
  --default-chat-template-kwargs "$DEFAULT_CHAT_TEMPLATE_KWARGS" \
  --override-generation-config "$GENERATION_CONFIG" \
  --enable-chunked-prefill \
  --enable-auto-tool-choice \
  --reasoning-effort-map '{"high":"xhigh","max":"xhigh","minimal":"low"}'
