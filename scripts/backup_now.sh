#!/bin/bash
# =============================================================
#  backup_now.sh — Backup manual on-demand via pgBackRest
#
#  Uso:
#    bash scripts/backup_now.sh [--type full|diff|incr] [--help]
#
#  Exemplos:
#    bash scripts/backup_now.sh                   # incremental (padrão)
#    bash scripts/backup_now.sh --type full       # backup full forçado
#    bash scripts/backup_now.sh --type diff       # backup differential
# =============================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${SCRIPT_DIR}/../.env"
BACKUP_TYPE="incr"

# ─── Argumentos ───────────────────────────────────────────────
usage() {
    echo "Uso: $(basename "$0") [--type full|diff|incr] [--help]"
    echo ""
    echo "Executa backup manual via pgBackRest."
    echo ""
    echo "Tipos:"
    echo "  full   Backup completo (mais demorado, base para restore)"
    echo "  diff   Differential desde o último full"
    echo "  incr   Incremental desde o último backup (padrão)"
    echo ""
    echo "Pré-requisito: container 'postgres' em execução."
    exit 0
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --type) BACKUP_TYPE="$2"; shift 2 ;;
        --help) usage ;;
        *) echo "Opção desconhecida: $1"; usage ;;
    esac
done

if [[ ! "$BACKUP_TYPE" =~ ^(full|diff|incr)$ ]]; then
    echo "ERRO: Tipo inválido '${BACKUP_TYPE}'. Use: full, diff ou incr"
    exit 1
fi

# ─── Carrega .env ─────────────────────────────────────────────
if [ -f "$ENV_FILE" ]; then
    set -a; source "$ENV_FILE"; set +a
else
    echo "ERRO: .env não encontrado."
    exit 1
fi

# ─── Verifica pré-condições ───────────────────────────────────
if ! docker ps --filter "name=postgres" --filter "status=running" -q | grep -q .; then
    echo "ERRO: Container 'postgres' não está em execução."
    exit 1
fi

# ─── Executa o backup ─────────────────────────────────────────
echo "[$(date '+%Y-%m-%d %H:%M:%S')] Iniciando backup ${BACKUP_TYPE} da stanza '${PGBACKREST_STANZA}'..."

START_TIME=$(date +%s)

docker exec postgres pgbackrest \
    --stanza="${PGBACKREST_STANZA}" \
    --config=/etc/pgbackrest/pgbackrest.conf \
    --type="${BACKUP_TYPE}" \
    --log-level-console=info \
    backup

END_TIME=$(date +%s)
DURATION=$((END_TIME - START_TIME))

echo "[$(date '+%Y-%m-%d %H:%M:%S')] Backup ${BACKUP_TYPE} concluído em ${DURATION}s."

# ─── Atualiza metadados de backup ─────────────────────────────
# Obtém o tamanho do último backup via pgbackrest info
BACKUP_SIZE=$(docker exec postgres pgbackrest \
    --stanza="${PGBACKREST_STANZA}" \
    --config=/etc/pgbackrest/pgbackrest.conf \
    --output=json info 2>/dev/null \
    | python3 -c "
import sys, json
data = json.load(sys.stdin)
backups = [b for s in data for b in s.get('backup', []) if b['type'] == '${BACKUP_TYPE}']
if backups:
    latest = sorted(backups, key=lambda b: b['timestamp']['stop'])[-1]
    print(latest.get('info', {}).get('size', 0))
else:
    print(0)
" 2>/dev/null || echo 0)

docker exec postgres psql -U "$POSTGRES_USER" -d postgres -c "
    INSERT INTO monitoring.backup_status (stanza, backup_type, last_backup_at, last_backup_size_bytes, updated_at)
    VALUES ('${PGBACKREST_STANZA}', '${BACKUP_TYPE}', NOW(), ${BACKUP_SIZE}, NOW())
    ON CONFLICT (stanza, backup_type)
    DO UPDATE SET
        last_backup_at         = EXCLUDED.last_backup_at,
        last_backup_size_bytes = EXCLUDED.last_backup_size_bytes,
        updated_at             = EXCLUDED.updated_at;
" 2>/dev/null && echo "[$(date '+%Y-%m-%d %H:%M:%S')] Metadados de backup atualizados." || true

echo ""
echo "Listagem dos backups disponíveis:"
docker exec postgres pgbackrest \
    --stanza="${PGBACKREST_STANZA}" \
    --config=/etc/pgbackrest/pgbackrest.conf \
    info
