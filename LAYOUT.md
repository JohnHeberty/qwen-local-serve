# Layout do projeto (evitar contaminação entre branches)

## Regra de ouro

**Nenhum peso de modelo, venv ou clone de engine fica dentro de um worktree.**
Tudo que é pesado e compartilhado vive fora do git, em `/root/qwen-assets/`.

```
/root/qwen-assets/            # compartilhado por TODAS as branches, fora do git
  models/
    Qwen3.8-27B-W4A16-AutoRound/
    Qwen3.8-27B-DFlash2-W4A16/
    Qwen3.8-27B-W4A16-AutoRound-fast/
    Qwen4-35B-A3B-int4-AutoRound/     # futuro
  engines/
    qwen38-27b-rtx3090/       # clone vLLM (syv-ai) + venv 9.6G — produção usa via symlink
    gpu-unlock/               # clone Zagitta (estudo, sem referências)
```

Nenhum clone externo fica dentro do worktree: `qwen38-27b-rtx3090` é um symlink
para `/root/qwen-assets/engines/qwen38-27b-rtx3090` (o `.env`, Makefile,
systemd unit e venv continuam válidos pelo caminho antigo).

## Worktrees (1 branch = 1 diretório)

| Diretório | Branch | Papel |
|---|---|---|
| `/root/qwen3` | `qwen3.8-vllm` | **Produção** — Qwen3.8-27B + DFlash2, vLLM 0.33, TP=2 |
| `/root/qwen4-35b` | `qwen4-35b-vllm` | Qwen4-35B-A3B, vLLM >=0.36, MTP nativo, TP=2 (não iniciado) |
| `/root/qwen-main` | `main` | Workspace uv (`src/qwen38-27b`, `src/qwen4-35b`, `src/shared`) — só código |

## Compatibilidade de caminhos

`/root/qwen3/qwen38-27b-rtx3090/models` é um **symlink** para
`/root/qwen-assets/models`, então o serviço em produção continua lendo o mesmo
caminho. Novos envs devem apontar direto para `/root/qwen-assets/models/...`.

## Ao criar uma branch nova

1. `git worktree add /root/qwen-<nome> <branch>` — nunca editar duas branches no mesmo diretório.
2. Configs apontam modelos para `/root/qwen-assets/models/...`.
3. `.gitignore` já cobre `models/`, `*.safetensors`, `*.gguf`, `engines/`.
4. Nada de `git checkout` dentro de `/root/qwen3` com a produção rodando.
