# CLAUDE.md

Orientações para o Claude Code nesta branch (`qwen4-35b-vllm`, worktree `/root/qwen4-35b`). Idioma: pt-BR em
`Makefile`, `README.md`, `LAYOUT.md` e este arquivo; o upstream clonado é em inglês.

## O que é
Servidor local do **Qwen4-35B-A3B** (vLLM 0.35 nightly + patches HyperQwen, MTP, 1x RTX 3090), porta **18020**,
modelo servido `qwen4`. O Qwen3.8-27B (produção histórica) vive na branch `qwen3.8-vllm` (`/root/qwen3`); a
`main` (`/root/qwen-main`) é só o workspace uv de código. Detalhes em [README.md](README.md) e [LAYOUT.md](LAYOUT.md).

## Regras
- **Mesma porta e mesma GPU do 3.8:** `systemctl start qwen4-35b` para o `qwen38-27b` (`Conflicts=`). Confira
  `make doctor` antes de assumir qual modelo está no ar.
- **Nada pesado no worktree.** Engine (`/root/qwen-assets/engines/qwen38-27b-rtx3090`, clone novo do upstream),
  venv (`.../venv-qwen4`) e pesos (`/root/qwen-assets/models/Qwen4-35B-A3B-HyperQwen-Vision`) ficam fora do git.
- Fonte da verdade da config de runtime: `.env` (gitignored; modelo em `env-examples/1xGPU-qwen4-35b-mtp/.env.example`).
  `scripts/start_qwen4.sh` traduz o `.env` para o `qwen4/serve.sh` do upstream (que tem defaults próprios por `MODE`).
- O `nvcc` do sistema é o 12.8: o FlashInfer precisa do CUDA 13 do venv + `libcudart.so` (o script já cuida).
- Commits: autor John Heberty, **sem Co-Authored-By**.

## Pegadinhas já vistas
- `MML=32768 SEQS=4 KVM=1600000000` (README do upstream) deu OOM no warm-up nesta 3090. Contexto longo: `SEQS=1`,
  `LOOKUP=0` (`qwen4/docs/long-contexts.md`).
- **Instância única texto+visão (2026-12-29):** `MODE=mtp MML=135168 SEQS=2 KVM=1820000000 LOOKUP=0`,
  modelo `Qwen4-35B-A3B-HyperQwen-Vision`, `HQ_LM_SCREEN=0` e flags de visão no `qwen4-35b.service`.
  Sobe sem OOM, pool 136.105 tokens (1,01x de 135.168), GPU 0 ~24,05 GB e GPU 1 livre (0 MB).
  Medido: texto ~195 tok/s (MTP), cache de prompt 2,4k 0,53 s -> 0,11 s, imagem ok. `KVM>=1900000000`
  ou `HQ_LM_SCREEN=1` estoura a VRAM no warm-up/MTP (o `--enforce-eager` sobe mas cai para ~20 tok/s,
  não usar). Os units `qwen4-vision.service` e `qwen4-router.service` foram removidos.
- **`SEQS=2` validado (2026-12-12):** com `MML=142080 KVM=2000000000 LOOKUP=0` sobe sem OOM e atende 2 clientes de texto em
  paralelo (`Running: 2 reqs` no log); `SEQS=1` enfileirava os demais. Os 2 dividem o pool de KV (~160k tokens no total) e a
  GPU 0 fica em ~23,9 de 24,5 GB — se aparecer OOM com duas sessões longas, volte a `SEQS=1` ou baixe `MML`/`KVM`.
- **Prompt cache (`PREFIX_CACHE=1`, 2026-12-13):** o upstream sobe com `--no-enable-prefix-caching`; o `start_qwen4.sh` acrescenta
  `--enable-prefix-caching` (o último flag vence). Fica na VRAM, dentro do pool de KV, não na RAM. Pool 158.722 → 150.313 tokens (-5%,
  ainda 1,06x o contexto de 142k). Medido: prompt de 9,4k tokens 13,7 s na 1ª vez, 0,17 s repetido. Só reaproveita o *prompt*, não a
  resposta. Com 2 sessões longas ao mesmo tempo o pool enche (KV 60-90%, houve preempção) e o cache é despejado.
- O HF devolve 429 para downloads sem token: use `HF_TOKEN` ou baixe arquivo a arquivo.
- O LoRA `opencode-adapted` não se aplica (é do 3.8).

## Clientes
[infra/](infra/): OpenCode (`.opencode/opencode.json` e `infra/opencode/config.json`, `vllm/qwen4`, contexto
140k/132k, output 16384), LiteLLM, OpenClaude, OpenClaw, Continue, Twinny, logrotate e o unit
[infra/qwen4-35b.service](infra/qwen4-35b.service). Todos apontam para `:18020` e o modelo `qwen4`.
