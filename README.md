# Qwen4-35B-A3B — servidor local de inferência

Servidor **vLLM** (0.35 nightly + 55 patches do [syv-ai/HyperQwen](https://github.com/syv-ai/HyperQwen), diretório
`qwen4/`) para o **Qwen4-35B-A3B** (MoE, 3B ativos) com decodificação especulativa **MTP**, em **uma** RTX 3090,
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
`MODE=mtp`, `MML=135168 SEQS=2 KVM=1820000000 LOOKUP=0`, com visão (`Qwen4-35B-A3B-HyperQwen-Vision`) no mesmo processo.

Clientes (OpenCode, LiteLLM, OpenClaude, OpenClaw, Continue, Twinny): [infra/](infra/), todos com o modelo `qwen4`.

## Medido
- Defaults do modo (4096 de contexto, 2 sequências): **200–250 tok/s** (2026-12-11, ~400 tokens).
- **Texto + visão em 1 GPU (2026-12-29):** `MML=135168 SEQS=2 KVM=1820000000 LOOKUP=0` com visão no mesmo
  processo (modelo `Qwen4-35B-A3B-HyperQwen-Vision`, `HQ_LM_SCREEN=0`). Boot ok, pool de KV 136.105 tokens
  (1,01x o contexto), GPU 0 em ~24,05 GB, GPU 1 livre (0 MB). Texto ~195 tok/s (MTP), prompt repetido de 2,4k
  tokens 0,53 s -> 0,11 s (prefix cache 35,5%), visão ok. Sem `HQ_LM_SCREEN=0` ou com `KVM=1900000000` o
  warm-up/MTP estoura a VRAM.

## Diferenças para o 3.8
- Sem LoRA `opencode-adapted` (treinado no 3.8); o OpenCode usa `vllm/qwen4` com thinking ligado.
- O patch local do 3.8 (teto de thinking `QWEN_DEFAULT_THINKING_BUDGET`, `repetition_detection`) e o
  `presence_penalty=1.0` do servidor **não existem** aqui: o Qwen4 roda com os defaults do card
  (temperature 1.0, top_k 20, top_p 0.95).
- 1 GPU (a GPU 1 fica livre), sem TP.
