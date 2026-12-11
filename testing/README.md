# testing/ — PP assimétrico vs TP com GPU_UTIL maior

Objetivo: **2 clientes simultâneos com 132k de contexto cada** (≈264k tokens de
KV) no Qwen3.8-27B, 2× RTX 3090.

Duas hipóteses testadas:

1. `testing/pp48-16/` — PP=2 com split de camadas `48,16` para jogar peso/compute
   na GPU0 (fria) e aliviar a GPU1 (quente, capada em 180 W).
2. `testing/tp090/` — manter TP=2 + DFlash2 e só subir `GPU_UTIL` de 0.65 para 0.90.

## Resumo dos resultados

| config | KV/GPU | pool de tokens | conc. @142k | 2×132k? |
|---|---|---|---|---|
| TP=2 + DFlash2, `GPU_UTIL=0.65` (produção) | 5,78 GiB | 168.457 | 1,19× | **não** |
| PP=2 48/16, `SPEC=off`, `GPU_UTIL=0.90` | 9,75 / 14,32 GiB | 205.012 | 1,44× | **não** |
| TP=2 + DFlash2, `GPU_UTIL=0.90` | 11,67 GiB | **340.712** | **2,40×** | **sim** |
| TP=2 + DFlash2, `GPU_UTIL=0.82` (aplicado) | 9,78 GiB | 285.558 | 2,01× | **sim** |

**Conclusão:** o PP assimétrico funciona (bootou no vLLM 0.33 com este modelo
multimodal), mas **não** entrega 2×132k: o pool de tokens continua clampado pelo
rank com menos KV livre (GPU0), então os ~11 GB extras alocados na GPU1 são
desperdiçados. A solução é muito mais simples: **TP=2 + DFlash2 com
`GPU_UTIL=0.90`**, que dá 340.712 tokens — 264.000 necessários + 29% de folga.

## PP=2 com `VLLM_PP_LAYER_PARTITION=48,16`

Config: `SPEC=off`, `MAX_LEN=142080`, `GPU_UTIL=0.90`, `MAX_SEQS=4`,
`--pipeline-parallel-size 2 --distributed-executor-backend mp`, sem LoRA.

- Boot OK (~2min46s), dois workers `Worker_PP0`/`Worker_PP1`.
- GPU0 (48 camadas): 9,75 GiB de KV, 22.514 MiB usados sob carga, 330 W, 75–80 °C.
- GPU1 (16 camadas): 14,32 GiB de KV *alocados*, 11.064 MiB usados, ~170 W, 81–82 °C.
- `GPU KV cache size: 205.012 tokens` / `Maximum concurrency @142k: 1,44×`.
- Ou seja: a assimetria de **pesos** acontece (GPU0 22,5 GB vs GPU1 11 GB), mas a
  de **KV** não — o `min_num_blocks` do planner encolhe os dois ranks ao menor.
- `SPEC=off` é obrigatório: PP + MTP/DFlash quebra (docs/multi-gpu.md).

## TP=2 + DFlash2 com `GPU_UTIL=0.90`

Mesma topologia da produção (TP=2, DFlash2, LoRA, `MAX_LEN=142080`), só mudando
`GPU_UTIL=0.65 → 0.90`.

- `Available KV cache memory: 11,67 GiB` por GPU.
- `GPU KV cache size: 340.712 tokens` / `Maximum concurrency @142k: 2,40×`.
- 340.712 > 264.000 → **2 clientes × 132k cabem**, com ~77k tokens de folga.
- VRAM sob carga: 23.480 / 24.576 MiB por GPU (~1,1 GB livres) — não sobra espaço
  para outro processo (ex.: Ollama) nas placas.
- Sob carga: GPU0 74–75 °C @ ~260 W; GPU1 83 °C @ 179 W (cap). A GPU1 continua
  quente; o limite é refrigeração/airflow, não o KV.

### Throughput (prompt ~28,5k tokens, 256 max_tokens, thinking desligado)

| config | TTFT c1 | TTFT c2 | decode c1 |
|---|---|---|---|
| TP=2 @0.65 | 30,2 s | 33,4 / 33,8 s | ~73 tok/s |
| TP=2 @0.90 | 32,0 s | 0,4 s (hit) / 34,6 s | ~71 tok/s |

O TTFT de ~30 s é prefill de ~28,5k tokens (~900 tok/s); o decode fica em ~70 tok/s.
O caso de 0,4 s é prefix-cache hit do mesmo prompt do teste anterior.

## Solução aplicada

`GPU_UTIL=0.82` no `/root/qwen3/.env` (só o necessário para 2×132k, sem gastar VRAM
à toa). Medido após reiniciar:

- `Available KV cache memory: 9,78 GiB` por GPU.
- `GPU KV cache size: 285.558 tokens` / `Maximum concurrency @142k: 2,01×`.
- 285.558 > 264.000 → 2×132k com ~21,5k tokens (8%) de folga.
- VRAM: 21.016 / 24.576 MiB por GPU (~3,5 GB livres, contra ~1,1 GB com 0.90).

## Arquivos

- `bench.py` — benchmark concorrente (TTFT, decode tok/s, usage), desliga thinking
  por request para o TTFT medir prefill e não o orçamento de reasoning.
- `pp48-16/run.sh` — A/B do PP assimétrico; para a produção, sobe na 18021 e
  restaura via `trap`.
- `tp090/run.sh` — A/B do TP=2 com `GPU_UTIL=0.90`; sobe na 18022 e restaura.
- Cada pasta tem `run.log`, `server.log`, JSONs de bench e amostras de `nvidia-smi`.
