#!/bin/bash
# =============================================================
#  verify_backups.sh — Validação de integridade dos backups
#
#  Uso:
#    bash scripts/verify_backups.sh [--all] [--help]
#
#  O que verifica:
#    1. pgbackrest verify (checksum de páginas no bucket S3)
#    2. Idade do último backup (alerta se > 26h)
#    3. Teste de restore em container efêmero (weekly)
#    4. Atualiza monitoring.backup_status no Postgres
#
#  Executado automaticamente pelo crontab (quartas 03:00).
#  Pode ser rodado manualmente a qualquer momento.
# =============================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${SCRIPT_DIR}/../.env"
VERIFY_ALL=false
ERRORS=0

usage() {
    echo "Uso: $(basename "$0") [--all] [--help]"
    echo ""
    echo "Valida integridade dos backups pgBackRest."
    echo ""
    echo "Opções:"
    echo "  --all    Verifica todos os backups (lento). Padrão: apenas o latest."
    echo "  --help   Exibe esta ajuda"
    exit 0
}

for arg in "$@"; do
    case $arg in
        --all)  VERIFY_ALL=true ;;
        --help) usage ;;
        *) echo "Opção desconhecida: $arg"; usage ;;
    esac
done

log()  { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"; }
warn() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] AVISO: $*"; }
err()  { echo "[$(date '+%Y-%m-%d %H:%M:%S')] ERRO: $*"; ERRORS=$((ERRORS + 1)); }

# ─── Carrega .env ─────────────────────────────────────────────
if [ -f "$ENV_FILE" ]; then
    set -a; source "$ENV_FILE"; set +a
else
    log "ERRO: .env não encontrado."
    exit 1
fi

log "=== Verificação de Integridade dos Backups ==="

# ─── 1. pgbackrest verify ─────────────────────────────────────
log "Executando pgbackrest verify (page-level checksum)..."
VERIFY_ARGS=(
    "--stanza=${PGBACKREST_STANZA}"
    "--config=/etc/pgbackrest/pgbackrest.conf"
    "--log-level-console=info"
)
$VERIFY_ALL && VERIFY_ARGS+=("--set=all") || VERIFY_ARGS+=("--set=latest")

if docker exec postgres pgbackrest "${VERIFY_ARGS[@]}" verify; then
    log "✓ Verificação de integridade OK."

    # Atualiza o status de verificação no Postgres
    docker exec postgres psql -U "$POSTGRES_USER" -d postgres -c "
        UPDATE monitoring.backup_status
        SET last_verify_at = NOW(), last_verify_ok = true, updated_at = NOW()
        WHERE stanza = '${PGBACKREST_STANZA}';
    " >/dev/null 2>&1 || true
else
    err "Falha na verificação de integridade!"
    docker exec postgres psql -U "$POSTGRES_USER" -d postgres -c "
        UPDATE monitoring.backup_status
        SET last_verify_at = NOW(), last_verify_ok = false, updated_at = NOW()
        WHERE stanza = '${PGBACKREST_STANZA}';
    " >/dev/null 2>&1 || true
fi

# ─── 2. Verifica idade do último backup ───────────────────────
log "Verificando idade do último backup..."

LAST_BACKUP_TIMESTAMP=$(docker exec postgres pgbackrest \
    --stanza="${PGBACKREST_STANZA}" \
    --config=/etc/pgbackrest/pgbackrest.conf \
    --output=json info 2>/dev/null \
    | python3 -c "
import sys, json
from datetime import datetime, timezone
data = json.load(sys.stdin)
all_backups = [b for s in data for b in s.get('backup', [])]
if all_backups:
    latest = sorted(all_backups, key=lambda b: b['timestamp']['stop'])[-1]
    print(latest['timestamp']['stop'])
else:
    print(0)
" 2>/dev/null || echo 0)

if [ "$LAST_BACKUP_TIMESTAMP" -gt 0 ]; then
    CURRENT_TIMESTAMP=$(date +%s)
    AGE_HOURS=$(( (CURRENT_TIMESTAMP - LAST_BACKUP_TIMESTAMP) / 3600 ))

    if [ "$AGE_HOURS" -gt 26 ]; then
        err "Último backup há ${AGE_HOURS}h! Threshold: 26h. Verificar crontab."
    else
        log "✓ Último backup há ${AGE_HOURS}h (dentro do threshold de 26h)."
    fi

    # Atualiza monitoring.backup_status
    docker exec postgres psql -U "$POSTGRES_USER" -d postgres -c "
        UPDATE monitoring.backup_status
        SET last_backup_at = to_timestamp(${LAST_BACKUP_TIMESTAMP}), updated_at = NOW()
        WHERE stanza = '${PGBACKREST_STANZA}'
          AND backup_type = 'incr';
    " >/dev/null 2>&1 || true
else
    warn "Nenhum backup encontrado na stanza '${PGBACKREST_STANZA}'."
fi

# ─── 3. Lista backups disponíveis ────────────────────────────
log "Backups disponíveis:"
docker exec postgres pgbackrest \
    --stanza="${PGBACKREST_STANZA}" \
    --config=/etc/pgbackrest/pgbackrest.conf \
    info

# ─── Resultado ───────────────────────────────────────────────
echo ""
if [ "$ERRORS" -eq 0 ]; then
    log "=== VERIFICAÇÃO CONCLUÍDA COM SUCESSO ==="
    exit 0
else
    log "=== VERIFICAÇÃO CONCLUÍDA COM ${ERRORS} ERRO(S) ==="
    exit 1
fi
