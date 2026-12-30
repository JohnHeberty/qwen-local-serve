# Qwen4-35B-A3B — servidor local de inferência

Servidor **vLLM** (0.35 nightly + 55 patches do [syv-ai/HyperQwen](https://github.com/syv-ai/HyperQwen), diretório
`qwen4/`) para o **Qwen4-35B-A3B** (MoE, 3B ativos) com decodificação especulativa **MTP**, em **TP=2** (2x RTX 3090),
API compatível com OpenAI em `http://localhost:18020/v1` (modelo `qwen4`).

Branch irmã do `qwen3.8-vllm` (produção do Qwen3.8-27B): mesma porta e mesma GPU, então **só um sobe por vez**
(os units têm `Conflicts=`). Estrutura de pastas e assets: [LAYOUT.md](LAYOUT.md).

## Uso
```bash
make setup           # .env -> venv (qwen4/install.sh) -> checkpoint (41 GB) -> service
make start           # para o qwen38-27b (Conflicts=) e sobe o qwen4-35b
make status / logs / doctor / test
```
Config em `.env` (exemplo: [env-examples/1xGPU-qwen4-35b-mtp/.env.example](env-examples/1xGPU-qwen4-35b-mtp/.env.example)):
`MODE=mtp`, `--tensor-parallel-size 2`, `MML=135168 SEQS=10 KVM=9000000000 LOOKUP=0`, `LOW_RAM=1`,
com visão (`Qwen4-35B-A3B-HyperQwen-Vision`) no mesmo processo; GPU 1 limitada a 180 W.

Clientes (OpenCode, LiteLLM, OpenClaude, OpenClaw, Continue, Twinny): [infra/](infra/), todos com o modelo `qwen4`.

## Medido
- Defaults do modo (4096 de contexto, 2 sequências): **200–250 tok/s** (2026-12-11, ~400 tokens).
- **TP=2 texto + visão (2026-12-29):** `MODE=mtp MML=135168 SEQS=10 KVM=9000000000 LOOKUP=0 LOW_RAM=1`
  com `--tensor-parallel-size 2` e `HQ_LM_SCREEN=0`. Pesos 10,53 GiB/GPU, KV 8,38 GiB/GPU (18 GB total),
  pool **1.299.674 tokens = 9,62x** o contexto de 135.168 (~**9 slots cheios de 132k** com prefix cache).
  GPU 0 ~23,7 GB (350 W) e GPU 1 ~23,7 GB (180 W). Medido: texto single ~132 tok/s (MTP), 8 streams curtos
  372 tok/s agregados, prompt repetido 2,4k 1,51 s -> 0,17 s, visão ok (prefix/MM cache ativos).
  `LOW_RAM=0` num host de 40 GB sofreu oom-kill no boot (tabela pinada de 32 GiB); o arquivo n-gram de 20 GiB
  fica no page cache com `LOW_RAM=1`. `--enforce-eager` derruba para ~20 tok/s, não usar.

## Diferenças para o 3.8
- Sem LoRA `opencode-adapted` (treinado no 3.8); o OpenCode usa `vllm/qwen4` com thinking ligado.
- O patch local do 3.8 (teto de thinking `QWEN_DEFAULT_THINKING_BUDGET`, `repetition_detection`) e o
  `presence_penalty=1.0` do servidor **não existem** aqui: o Qwen4 roda com os defaults do card
  (temperature 1.0, top_k 20, top_p 0.95).
- TP=2 nas duas GPUs (pesos e KV divididos); GPU 1 limitada a 180 W.
