#!/bin/bash
# =============================================================
#  restore.sh — Restore guiado do PostgreSQL via pgBackRest
#
#  Uso:
#    bash scripts/restore.sh [--help]
#    bash scripts/restore.sh --set <backup-label>
#    bash scripts/restore.sh --target "2026-05-12 14:30:00"
#
#  ATENÇÃO: Este script PARA o PostgreSQL e sobrescreve os dados.
#           Faça um backup before se possível:
#             bash scripts/backup_now.sh --type full
#
#  RTO estimado: ~30min para 100GB de dados
#  RPO com WAL archiving: perda máxima de 5min (intervalo de archive)
# =============================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${SCRIPT_DIR}/../.env"
RESTORE_SET=""
RESTORE_TARGET=""
RESTORE_TARGET_ACTION="promote"

usage() {
    echo "Uso: $(basename "$0") [OPTIONS]"
    echo ""
    echo "Restore guiado do PostgreSQL via pgBackRest."
    echo ""
    echo "Opções:"
    echo "  --set <label>          Restore de um backup específico (use 'info' para listar)"
    echo "  --target <timestamp>   Restore PITR até um ponto no tempo (ex: '2026-05-12 14:30:00')"
    echo "  --list                 Lista backups disponíveis e sai"
    echo "  --help                 Exibe esta ajuda"
    echo ""
    echo "Sem argumentos: restaura o backup mais recente (latest)."
    echo ""
    echo "Exemplos:"
    echo "  bash restore.sh --list"
    echo "  bash restore.sh"
    echo "  bash restore.sh --set 20260512-020000F"
    echo "  bash restore.sh --target '2026-05-12 14:30:00+00'"
    exit 0
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --set)    RESTORE_SET="$2"; shift 2 ;;
        --target) RESTORE_TARGET="$2"; shift 2 ;;
        --list)
            if [ -f "$ENV_FILE" ]; then set -a; source "$ENV_FILE"; set +a; fi
            docker exec postgres pgbackrest \
                --stanza="${PGBACKREST_STANZA:-main}" \
                --config=/etc/pgbackrest/pgbackrest.conf \
                info
            exit 0
            ;;
        --help) usage ;;
        *) echo "Opção desconhecida: $1"; usage ;;
    esac
done

# ─── Carrega .env ─────────────────────────────────────────────
if [ -f "$ENV_FILE" ]; then
    set -a; source "$ENV_FILE"; set +a
else
    echo "ERRO: .env não encontrado."
    exit 1
fi

# ─── Confirmações de segurança ───────────────────────────────
echo "╔══════════════════════════════════════════════════════════╗"
echo "║              RESTORE — OPERAÇÃO DESTRUTIVA               ║"
echo "╚══════════════════════════════════════════════════════════╝"
echo ""
echo "ATENÇÃO: Este processo irá:"
echo "  1. PARAR o PostgreSQL (indisponibilidade)"
echo "  2. SOBRESCREVER os dados atuais"
echo "  3. Reiniciar o PostgreSQL a partir do backup"
echo ""
if [ -n "$RESTORE_SET" ]; then
    echo "  Backup: ${RESTORE_SET}"
elif [ -n "$RESTORE_TARGET" ]; then
    echo "  PITR target: ${RESTORE_TARGET}"
else
    echo "  Backup: latest (mais recente)"
fi
echo ""
echo "Backups disponíveis:"
docker exec postgres pgbackrest \
    --stanza="${PGBACKREST_STANZA}" \
    --config=/etc/pgbackrest/pgbackrest.conf \
    info
echo ""
read -rp "Digite 'CONFIRMAR' para prosseguir: " CONFIRM
if [ "$CONFIRM" != "CONFIRMAR" ]; then
    echo "Restore cancelado."
    exit 0
fi

read -rp "Qual o motivo do restore? (para log de auditoria): " RESTORE_REASON

# ─── Executa o restore ───────────────────────────────────────
echo ""
echo "[$(date '+%Y-%m-%d %H:%M:%S')] Parando PostgreSQL..."
docker stop postgres

echo "[$(date '+%Y-%m-%d %H:%M:%S')] Iniciando restore..."

# Monta os argumentos do pgbackrest
PGBACKREST_ARGS=(
    "--stanza=${PGBACKREST_STANZA}"
    "--config=/etc/pgbackrest/pgbackrest.conf"
    "--delta"         # delta restore: só restaura o que mudou (mais rápido)
    "--log-level-console=info"
)

[ -n "$RESTORE_SET" ]    && PGBACKREST_ARGS+=("--set=${RESTORE_SET}")
[ -n "$RESTORE_TARGET" ] && PGBACKREST_ARGS+=(
    "--target=${RESTORE_TARGET}"
    "--target-action=${RESTORE_TARGET_ACTION}"
)

# pgbackrest restore roda diretamente no volume (não precisa do postgres em execução)
docker run --rm \
    --volumes-from postgres \
    --env-file "$ENV_FILE" \
    monumentos/postgres:16-postgis \
    pgbackrest "${PGBACKREST_ARGS[@]}" restore

echo "[$(date '+%Y-%m-%d %H:%M:%S')] Restore concluído. Reiniciando PostgreSQL..."
docker start postgres

# Aguarda o Postgres ficar pronto
echo "[$(date '+%Y-%m-%d %H:%M:%S')] Aguardando PostgreSQL iniciar..."
for i in $(seq 1 30); do
    if docker exec postgres pg_isready -U "$POSTGRES_USER" >/dev/null 2>&1; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] PostgreSQL pronto."
        break
    fi
    echo "  Tentativa ${i}/30..."
    sleep 5
done

echo ""
echo "[$(date '+%Y-%m-%d %H:%M:%S')] Restore finalizado com sucesso."
echo "  Motivo: ${RESTORE_REASON}"
echo ""
echo "PRÓXIMOS PASSOS:"
echo "  1. Verificar logs: docker logs postgres --tail 100"
echo "  2. Executar healthcheck: bash scripts/healthcheck.sh --verbose"
echo "  3. Executar backup full após o restore: bash scripts/backup_now.sh --type full"
