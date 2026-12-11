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
`MODE=mtp`, `MML=142080 SEQS=1 KVM=2000000000 LOOKUP=0` (mesmo contexto do 3.8).

Clientes (OpenCode, LiteLLM, OpenClaude, OpenClaw, Continue, Twinny): [infra/](infra/), todos com o modelo `qwen4`.

## Medido
- Defaults do modo (4096 de contexto, 2 sequências): **200–250 tok/s** (2026-12-11, ~400 tokens).
- **Contexto 142080 não foi validado ainda.** O upstream mede `MML=163840 SEQS=1 KVM=2200000000 LOOKUP=0`
  (`qwen4/docs/long-contexts.md`). O ajuste `MML=32768 SEQS=4 KVM=1600000000` deu OOM no warm-up nesta 3090.
  Se o 142080 der OOM, desça (`MML=65536 KVM=900000000`) e registre aqui.

## Diferenças para o 3.8
- Sem LoRA `opencode-adapted` (treinado no 3.8); o OpenCode usa `vllm/qwen4` com thinking ligado.
- O patch local do 3.8 (teto de thinking `QWEN_DEFAULT_THINKING_BUDGET`, `repetition_detection`) e o
  `presence_penalty=1.0` do servidor **não existem** aqui: o Qwen4 roda com os defaults do card
  (temperature 1.0, top_k 20, top_p 0.95).
- 1 GPU (a GPU 1 fica livre), sem TP.
