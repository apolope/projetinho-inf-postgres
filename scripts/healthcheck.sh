#!/bin/bash
# =============================================================
#  healthcheck.sh — Smoke test pós-deploy
#
#  Verifica:
#    1. PostgreSQL aceita conexões
#    2. Todos os databases existem
#    3. Extensões críticas estão instaladas
#    4. PgBouncer está responendo
#    5. pgBackRest consegue conectar ao Postgres
#    6. postgres_exporter está expondo métricas
#
#  Uso:
#    bash scripts/healthcheck.sh [--verbose]
#    bash scripts/healthcheck.sh --help
#
#  Saída:
#    0 = todos os checks passaram
#    1 = um ou mais checks falharam
# =============================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${SCRIPT_DIR}/../.env"
VERBOSE=false
FAILED=0

# ─── Helpers ──────────────────────────────────────────────────
usage() {
    echo "Uso: $(basename "$0") [--verbose] [--help]"
    echo ""
    echo "Smoke test pós-deploy para a camada Postgres."
    echo ""
    echo "Opções:"
    echo "  --verbose   Exibe saída detalhada de cada check"
    echo "  --help      Exibe esta ajuda"
    exit 0
}

log()  { echo "[$(date '+%H:%M:%S')] $*"; }
ok()   { echo "  ✓ $*"; }
fail() { echo "  ✗ $* (FALHOU)"; FAILED=$((FAILED + 1)); }
info() { $VERBOSE && echo "    → $*" || true; }

check() {
    local description="$1"
    shift
    log "Verificando: ${description}"
    if "$@" 2>&1 | (if $VERBOSE; then cat; else >/dev/null; fi); then
        ok "${description}"
    else
        fail "${description}"
    fi
}

# ─── Argumentos ───────────────────────────────────────────────
for arg in "$@"; do
    case $arg in
        --verbose) VERBOSE=true ;;
        --help)    usage ;;
        *) echo "Opção desconhecida: $arg"; usage ;;
    esac
done

# ─── Carrega .env ─────────────────────────────────────────────
if [ -f "$ENV_FILE" ]; then
    # shellcheck source=/dev/null
    set -a; source "$ENV_FILE"; set +a
else
    echo "ERRO: .env não encontrado em ${ENV_FILE}"
    echo "Copie .env.example para .env e preencha os valores."
    exit 1
fi

log "=== Healthcheck da Camada Postgres ==="

# ─── 1. PostgreSQL direto ────────────────────────────────────
check "PostgreSQL aceita conexões" \
    docker exec postgres pg_isready -U "$POSTGRES_USER" -d postgres

check "Database api_db existe" \
    docker exec postgres psql -U "$POSTGRES_USER" -lqt \
    -c "SELECT 1 FROM pg_database WHERE datname = '${POSTGRES_API_DB}'" \
    | grep -q 1

check "Database authentik_db existe" \
    docker exec postgres psql -U "$POSTGRES_USER" -lqt \
    -c "SELECT 1 FROM pg_database WHERE datname = '${POSTGRES_AUTHENTIK_DB}'" \
    | grep -q 1

check "Database glitchtip_db existe" \
    docker exec postgres psql -U "$POSTGRES_USER" -lqt \
    -c "SELECT 1 FROM pg_database WHERE datname = '${POSTGRES_GLITCHTIP_DB}'" \
    | grep -q 1

check "PostGIS instalado em api_db" \
    docker exec postgres psql -U "$POSTGRES_USER" -d "$POSTGRES_API_DB" \
    -c "SELECT PostGIS_Version();" -t | grep -q "POSTGIS="

check "pg_stat_statements instalado" \
    docker exec postgres psql -U "$POSTGRES_USER" -d postgres \
    -c "SELECT 1 FROM pg_extension WHERE extname = 'pg_stat_statements'" -t | grep -q 1

check "Role api_owner existe" \
    docker exec postgres psql -U "$POSTGRES_USER" -d postgres \
    -c "SELECT 1 FROM pg_roles WHERE rolname = '${POSTGRES_API_USER}'" -t | grep -q 1

check "Tabela audit.audit_log existe em api_db" \
    docker exec postgres psql -U "$POSTGRES_USER" -d "$POSTGRES_API_DB" \
    -c "SELECT 1 FROM information_schema.tables WHERE table_schema='audit' AND table_name='audit_log'" -t | grep -q 1

# ─── 2. PgBouncer ────────────────────────────────────────────
check "PgBouncer container rodando" \
    docker ps --filter "name=pgbouncer" --filter "status=running" -q | grep -q .

check "PgBouncer responde na porta 6432" \
    docker exec pgbouncer psql \
    -h 127.0.0.1 -p 6432 -U "$PGBOUNCER_STATS_USER" pgbouncer \
    -c "SHOW VERSION" -t 2>/dev/null | grep -q PgBouncer

# ─── 3. pgBackRest ───────────────────────────────────────────
check "pgBackRest container rodando" \
    docker ps --filter "name=pgbackrest" --filter "status=running" -q | grep -q .

check "pgBackRest stanza info acessível" \
    docker exec postgres pgbackrest \
    --stanza="${PGBACKREST_STANZA}" \
    --config=/etc/pgbackrest/pgbackrest.conf \
    info 2>&1 | grep -q "${PGBACKREST_STANZA}"

# ─── 4. postgres_exporter ────────────────────────────────────
check "postgres_exporter container rodando" \
    docker ps --filter "name=postgres-exporter" --filter "status=running" -q | grep -q .

check "postgres_exporter expondo métricas" \
    curl -sf http://localhost:9187/metrics | grep -q "pg_up 1"

# ─── Resultado ───────────────────────────────────────────────
echo ""
if [ "$FAILED" -eq 0 ]; then
    log "=== TODOS OS CHECKS PASSARAM ✓ ==="
    exit 0
else
    log "=== ${FAILED} CHECK(S) FALHARAM ✗ ==="
    log "Execute com --verbose para detalhes."
    exit 1
fi
