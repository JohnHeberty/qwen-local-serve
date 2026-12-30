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
`MODE=mtp`, `--tensor-parallel-size 2`, `MML=262144 SEQS=5 KVM=9200000000 LOOKUP=0`, `LOW_RAM=1`,
com visão (`Qwen4-35B-A3B-HyperQwen-Vision`) no mesmo processo; GPU 1 limitada a 180 W.

Clientes (OpenCode, LiteLLM, OpenClaude, OpenClaw, Continue, Twinny): [infra/](infra/), todos com o modelo `qwen4`.

## Medido
- Defaults do modo (4096 de contexto, 2 sequências): **200–250 tok/s** (2026-12-11, ~400 tokens).
- **TP=2 texto + visão 256k (2026-12-30):** `MODE=mtp MML=262144 SEQS=5 KVM=9200000000 LOOKUP=0 LOW_RAM=1`
  com `--tensor-parallel-size 2` e `HQ_LM_SCREEN=0`. Pesos 10,53 GiB/GPU, KV 8,57 GiB/GPU,
  pool **1.385.478 tokens = 5,29x** o contexto de 262.144 (**5 slots cheios de 256k**).
  GPU 0 ~22,7 GB (350 W) e GPU 1 ~22,7 GB (180 W), ~1,4 GiB livres/GPU. Medido: texto single ~145 tok/s (MTP),
  5 streams curtos ~336 tok/s agregados, visão ok, 5 requisições simultâneas de ~260k completaram sem OOM
  (prefill serializado ~86 s cada, 433 s no total). `thinking_token_budget` funciona (1024 -> 662 reasoning);
  servidor aceita saída de 20k tokens (sem teto interno de 16k — o teto era do cliente).
  `prewarm_ngram.sh` (ExecStartPost) aquece o `ple-ngram` (19,07 GiB) no page cache após o `/health`:
  libera o cache dos pesos e mantém 100% do n-gram residente (19,07 GiB; ~99% em host de 32 GiB) (single 136 -> 147 tok/s).
  `LOW_RAM=0` num host de 40 GB sofreu oom-kill no boot (tabela pinada de 32 GiB); com `LOW_RAM=1` o arquivo
  n-gram fica no page cache. `--enforce-eager` derruba para ~20 tok/s, não usar.

## Diferenças para o 3.8
- Sem LoRA `opencode-adapted` (treinado no 3.8); o OpenCode usa `vllm/qwen4` com thinking ligado.
- O patch local do 3.8 (teto de thinking `QWEN_DEFAULT_THINKING_BUDGET`, `repetition_detection`) e o
  `presence_penalty=1.0` do servidor **não existem** aqui: o Qwen4 roda com os defaults do card
  (temperature 1.0, top_k 20, top_p 0.95).
- TP=2 nas duas GPUs (pesos e KV divididos); GPU 1 limitada a 180 W.
