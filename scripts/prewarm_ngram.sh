#!/usr/bin/env bash
# Prewarm the n-gram table into the Linux page cache after the server is healthy.
# LOW_RAM=1 reads ple-ngram.safetensors on demand; keeping it in page cache removes most of the disk cost.
# Skipped when LOW_RAM=0 (the expanded table is pinned in RAM by the workers).
# Never fails the service: logs status and exits 0.
set -u

NGRAM_FILE=${NGRAM_FILE:-/root/qwen-assets/models/Qwen4-35B-A3B-HyperQwen/ple-ngram.safetensors}
HEALTH_URL=${HEALTH_URL:-http://127.0.0.1:18020/health}
WAIT_SECS=${WAIT_SECS:-600}
LOG_PREFIX="prewarm-ngram"

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') ${LOG_PREFIX}: $*"; }

# Com LOW_RAM=0 a tabela n-gram fica pinada na RAM do processo; prewarm do arquivo e desnecessario.
if [ "${LOW_RAM:-1}" = "0" ]; then
    log "LOW_RAM=0 (tabela pinada na RAM); prewarm dispensado"
    exit 0
fi

if [ ! -r "$NGRAM_FILE" ]; then
    log "arquivo ausente/ilegivel: $NGRAM_FILE (ignorado)"
    exit 0
fi

# Wait for the API to answer /health (weights loaded, warmup done) before competing for disk/page cache.
for _ in $(seq 1 "$WAIT_SECS"); do
    if curl -sf -m 2 "$HEALTH_URL" >/dev/null 2>&1; then
        break
    fi
    sleep 1
done
if ! curl -sf -m 2 "$HEALTH_URL" >/dev/null 2>&1; then
    log "servidor nao ficou saudavel em ${WAIT_SECS}s; abortando"
    exit 0
fi

# Os pesos ja estao na VRAM e nao sao mais lidos; liberar o page cache deles deixa espaco para o n-gram.
# (Sem isso o kernel mantem ~14 GiB de pesos e so ~7 GiB do n-gram cabem no page cache.)
if command -v python3 >/dev/null 2>&1; then
    python3 - "$NGRAM_FILE" "${MODEL:-}" <<'PY' 2>/dev/null || true
import os, sys
ngram = os.path.realpath(sys.argv[1])
roots = {os.path.dirname(ngram)}
model = sys.argv[2] if len(sys.argv) > 2 else ""
if model:
    roots.add(os.path.realpath(model))
seen = set()
for root in roots:
    for dp, _, fns in os.walk(root):
        for fn in fns:
            p = os.path.realpath(os.path.join(dp, fn))
            if p in seen or p == ngram:
                continue
            seen.add(p)
            try:
                if os.stat(p).st_size < 1_000_000:
                    continue
                fd = os.open(p, os.O_RDONLY)
                os.posix_fadvise(fd, 0, 0, os.POSIX_FADV_DONTNEED)
                os.close(fd)
            except OSError:
                pass
PY
fi

log "inicio da leitura de $NGRAM_FILE"
if ! cat "$NGRAM_FILE" > /dev/null; then
    log "falha ao ler $NGRAM_FILE (ignorado)"
    exit 0
fi
if command -v python3 >/dev/null 2>&1 && [ -f /root/qwen4-35b/scripts/ngram_resident.py ]; then
    log "$(python3 /root/qwen4-35b/scripts/ngram_resident.py "$NGRAM_FILE" 2>&1 || true)"
fi
log "fim"
exit 0
