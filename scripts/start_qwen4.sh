#!/usr/bin/env bash
# Boot do Qwen4-35B-A3B com o stack HyperQwen (syv-ai): vLLM 0.35 nightly + 55 patches, TP=2 em 2x RTX 3090.
#
# Uso:
#   scripts/start_qwen4.sh              # MODE=mtp (1 usuario), defaults do modo (4k ctx, 2 seqs), LOW_RAM
#   MODE=conc scripts/start_qwen4.sh    # throughput, 96 seqs x 2k
#   MODE=dflash scripts/start_qwen4.sh  # codigo/edicao (precisa do drafter de 0.8 GB)
#
# Nao usar junto com a producao 3.8: as duas querem a GPU.
set -euo pipefail

HYPERQWEN=${HYPERQWEN:-/root/qwen-assets/engines/qwen38-27b-rtx3090}
VENV=${VENV:-/root/qwen-assets/engines/venv-qwen4}
MODEL=${MODEL:-/root/qwen-assets/models/Qwen4-35B-A3B-HyperQwen}

: "${MODE:=mtp}"
: "${PORT:=18020}"
# MML/SEQS/KVM/LOOKUP: sem valor, vale o default do proprio modo (mtp: 4096 / 2 / 700 MB), validado na 3090.
# O "coding agents" do README (MML=32768 SEQS=4 KVM=1600000000) deu OOM no warm-up aqui (2026-12-11).
# Contexto longo (docs/long-contexts.md do upstream): MML=163840 SEQS=1 KVM=2200000000 LOOKUP=0 (12,2 KB/token).
# O .env (systemd) pede contexto 132k em TP=2: MML=135168 SEQS=10 KVM=9000000000 LOOKUP=0 LOW_RAM=1 (com visao).
: "${HOST:=0.0.0.0}"    # o serve.sh do upstream fixa 127.0.0.1; o ultimo --host vence
: "${LOW_RAM:=1}"        # tabela n-gram lida do disco: host de 16 GB

[ -f "$MODEL/config.json" ] || { echo "checkpoint ausente em $MODEL" >&2; exit 2; }
[ -x "$VENV/bin/python" ] || { echo "venv ausente em $VENV: bash qwen4/install.sh" >&2; exit 2; }

# O nvcc do sistema e o 12.8 (sem --compress-mode nem cuda_runtime.h): usa o toolchain CUDA 13 do venv e um
# libcudart.so (o wheel so traz .so.13) para o FlashInfer compilar o modulo de sampling no 1o boot.
CU13="$VENV/lib/python3.12/site-packages/nvidia/cu13"
CUDA_LIBS="$(dirname "$HYPERQWEN")/cuda-libs"
mkdir -p "$CUDA_LIBS" && ln -sf "$CU13/lib/libcudart.so.13" "$CUDA_LIBS/libcudart.so"

args=(MODE="$MODE" PORT="$PORT" LOW_RAM="$LOW_RAM" MODEL="$MODEL" VENV="$VENV"
      CUDA_HOME="$CU13" LIBRARY_PATH="$CUDA_LIBS:$CU13/lib" PATH="$CU13/bin:$PATH")
for v in MML SEQS KVM LOOKUP; do [ -n "${!v:-}" ] && args+=("$v=${!v}"); done

# Prompt cache (prefix caching): o serve.sh do upstream liga --no-enable-prefix-caching; o ultimo flag vence.
# So vale em MODE=mtp/dflash (MODE=conc recusa). Custa ~10-18% do pool de KV; reaproveita o prompt, nao a resposta.
extra=()
[ "${PREFIX_CACHE:-0}" = 1 ] && [ "$MODE" != conc ] && extra+=(--enable-prefix-caching)

exec env "${args[@]}" bash "$HYPERQWEN/qwen4/serve.sh" --host "$HOST" "${extra[@]}" "$@"
