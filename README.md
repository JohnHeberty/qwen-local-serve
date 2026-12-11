# qwen-local-serve

Monorepo ([uv workspace](https://docs.astral.sh/uv/concepts/projects/workspaces/)) com o código
de cada deploy local do Qwen. Os pesos dos modelos e os engines **não ficam aqui** — vivem em
`/root/qwen-assets/` (fora do git).

## Estrutura

```
.
├── pyproject.toml        # raiz do workspace (sem pacote)
├── uv.lock
├── .python-version       # 3.12
└── src/
    ├── qwen38-27b/       # Qwen3.8-27B: vLLM 0.33, DFlash2, TP=2
    ├── qwen4-35b/        # Qwen4-35B-A3B: vLLM >= 0.36, MTP nativo, TP=2
    └── shared/           # CLI + utilitários (cliente OpenAI, benchmarks)
```

## Uso

```bash
uv sync                 # cria .venv e instala os membros do workspace
uv run qwen-serve       # CLI compartilhada (lista os deploys)
uv run qwen-serve --endpoint
uv run python -c "import qwen38_27b, qwen4_35b, shared"
```

Adicionar um projeto novo:

```bash
uv init --lib src/<nome>
uv sync
```

## Branches

| Branch | Papel |
|---|---|
| `main` | este workspace (código, sem pesos) — worktree em `/root/qwen-main` |
| `qwen3.8-vllm` | infra de produção do Qwen3.8-27B (Makefile, systemd, envs, scripts) |
| `qwen4-35b-vllm` | infra do Qwen4-35B-A3B (env example + launcher, ainda não iniciado) |

## Assets compartilhados (fora do repo)

```
/root/qwen-assets/
├── models/                     # pesos INT4/AutoRound/DFlash2 (~18G)
└── engines/qwen38-27b-rtx3090/ # clone vLLM (syv-ai) + venv
```

Regra: nada pesado dentro de um worktree. Ver `LAYOUT.md` nas branches de infra.
