#!/bin/bash
# =============================================================
#  create_database.sh — Provisiona um novo database para um serviço
#
#  Uso:
#    bash scripts/create_database.sh --name myservice_db --owner myservice_owner
#    bash scripts/create_database.sh --help
#
#  O que faz:
#    1. Cria a role owner (com senha gerada ou fornecida)
#    2. Cria o database com o owner correto
#    3. Instala extensões solicitadas
#    4. Configura permissões mínimas
#    5. Adiciona o usuário ao userlist.txt do PgBouncer
# =============================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${SCRIPT_DIR}/../.env"
DB_NAME=""
OWNER_ROLE=""
OWNER_PASSWORD=""
EXTENSIONS=""
ADD_READONLY=false
ADD_POSTGIS=false

usage() {
    echo "Uso: $(basename "$0") [OPTIONS]"
    echo ""
    echo "Provisiona um novo database para um novo serviço."
    echo ""
    echo "Opções obrigatórias:"
    echo "  --name <database_name>    Nome do database (ex: newservice_db)"
    echo "  --owner <role_name>       Nome da role owner (ex: newservice_owner)"
    echo ""
    echo "Opções opcionais:"
    echo "  --password <senha>        Senha da role (padrão: gera automaticamente)"
    echo "  --extensions <ext1,ext2>  Extensões a instalar (ex: uuid-ossp,pg_trgm)"
    echo "  --postgis                 Instala PostGIS no database"
    echo "  --readonly                Cria role read-only adicional"
    echo "  --help                    Exibe esta ajuda"
    exit 0
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --name)       DB_NAME="$2";         shift 2 ;;
        --owner)      OWNER_ROLE="$2";      shift 2 ;;
        --password)   OWNER_PASSWORD="$2";  shift 2 ;;
        --extensions) EXTENSIONS="$2";      shift 2 ;;
        --postgis)    ADD_POSTGIS=true;      shift ;;
        --readonly)   ADD_READONLY=true;     shift ;;
        --help)       usage ;;
        *) echo "Opção desconhecida: $1"; usage ;;
    esac
done

[ -z "$DB_NAME" ]    && { echo "ERRO: --name é obrigatório."; usage; }
[ -z "$OWNER_ROLE" ] && { echo "ERRO: --owner é obrigatório."; usage; }

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"; }

if [ -f "$ENV_FILE" ]; then
    set -a; source "$ENV_FILE"; set +a
else
    log "ERRO: .env não encontrado."
    exit 1
fi

# Gera senha se não fornecida
if [ -z "$OWNER_PASSWORD" ]; then
    OWNER_PASSWORD=$(< /dev/urandom tr -dc 'A-Za-z0-9!@#%^&*()-_=+' | head -c 32)
    log "Senha gerada para ${OWNER_ROLE}: ${OWNER_PASSWORD}"
    log "IMPORTANTE: Copie esta senha para o .env do serviço correspondente!"
fi

echo "╔══════════════════════════════════════════════════════════╗"
echo "║         PROVISIONAMENTO DE NOVO DATABASE                 ║"
echo "╚══════════════════════════════════════════════════════════╝"
echo ""
echo "  Database : ${DB_NAME}"
echo "  Owner    : ${OWNER_ROLE}"
echo "  PostGIS  : ${ADD_POSTGIS}"
echo "  Read-only: ${ADD_READONLY}"
[ -n "$EXTENSIONS" ] && echo "  Extensões: ${EXTENSIONS}"
echo ""
read -rp "Confirma? [s/N]: " CONFIRM
[[ "$CONFIRM" =~ ^[Ss]$ ]] || { echo "Cancelado."; exit 0; }

# ─── Cria a role e o database ────────────────────────────────
docker exec postgres psql -U "$POSTGRES_USER" -d postgres <<-EOSQL

    DO \$\$ BEGIN
        IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${OWNER_ROLE}') THEN
            CREATE ROLE ${OWNER_ROLE}
                LOGIN
                PASSWORD '${OWNER_PASSWORD}'
                NOSUPERUSER NOCREATEDB NOCREATEROLE
                CONNECTION LIMIT 50
                IN ROLE app_base;
            RAISE NOTICE 'Role % criada.', '${OWNER_ROLE}';
        ELSE
            RAISE NOTICE 'Role % já existe.', '${OWNER_ROLE}';
        END IF;
    END \$\$;

EOSQL

# Cria database (fora do bloco DO pois createdb não pode estar dentro)
docker exec postgres psql -U "$POSTGRES_USER" -d postgres \
    -c "SELECT 1 FROM pg_database WHERE datname = '${DB_NAME}'" -t \
    | grep -q 1 || \
    docker exec postgres createdb \
        --username="$POSTGRES_USER" \
        --owner="${OWNER_ROLE}" \
        --encoding=UTF8 \
        --lc-collate=pt_BR.UTF-8 \
        --lc-ctype=pt_BR.UTF-8 \
        --template=template0 \
        "${DB_NAME}"

log "✓ Database '${DB_NAME}' criado."

# ─── Instala extensões ────────────────────────────────────────
PSQL_INSTALL="CREATE EXTENSION IF NOT EXISTS pg_stat_statements;"
PSQL_INSTALL+=" CREATE EXTENSION IF NOT EXISTS \"uuid-ossp\";"

if $ADD_POSTGIS; then
    PSQL_INSTALL+=" CREATE EXTENSION IF NOT EXISTS postgis;"
    PSQL_INSTALL+=" CREATE EXTENSION IF NOT EXISTS postgis_topology;"
    log "PostGIS incluído."
fi

if [ -n "$EXTENSIONS" ]; then
    IFS=',' read -ra EXT_LIST <<< "$EXTENSIONS"
    for ext in "${EXT_LIST[@]}"; do
        PSQL_INSTALL+=" CREATE EXTENSION IF NOT EXISTS \"${ext}\";"
    done
fi

docker exec postgres psql -U "$POSTGRES_USER" -d "${DB_NAME}" -c "$PSQL_INSTALL"
log "✓ Extensões instaladas."

# ─── Configura permissões ────────────────────────────────────
docker exec postgres psql -U "$POSTGRES_USER" -d "${DB_NAME}" <<-EOSQL

    GRANT ALL PRIVILEGES ON DATABASE ${DB_NAME} TO ${OWNER_ROLE};
    REVOKE CONNECT ON DATABASE ${DB_NAME} FROM PUBLIC;
    GRANT CONNECT ON DATABASE ${DB_NAME} TO ${POSTGRES_EXPORTER_USER:-postgres_exporter};

EOSQL

# ─── Role read-only opcional ──────────────────────────────────
if $ADD_READONLY; then
    RO_ROLE="${OWNER_ROLE%_owner}_readonly"
    RO_PASSWORD=$(< /dev/urandom tr -dc 'A-Za-z0-9!@#%^&*()-_=+' | head -c 32)
    log "Criando role read-only: ${RO_ROLE}"
    log "Senha ${RO_ROLE}: ${RO_PASSWORD}"

    docker exec postgres psql -U "$POSTGRES_USER" -d "$DB_NAME" <<-EOSQL
        DO \$\$ BEGIN
            IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${RO_ROLE}') THEN
                CREATE ROLE ${RO_ROLE} LOGIN PASSWORD '${RO_PASSWORD}'
                    NOSUPERUSER NOCREATEDB NOCREATEROLE CONNECTION LIMIT 10;
            END IF;
        END \$\$;

        GRANT CONNECT ON DATABASE ${DB_NAME} TO ${RO_ROLE};
        GRANT USAGE ON SCHEMA public TO ${RO_ROLE};
        GRANT SELECT ON ALL TABLES IN SCHEMA public TO ${RO_ROLE};
        ALTER DEFAULT PRIVILEGES FOR ROLE ${OWNER_ROLE} IN SCHEMA public
            GRANT SELECT ON TABLES TO ${RO_ROLE};
EOSQL
fi

# ─── Atualiza userlist.txt do PgBouncer ───────────────────────
log "Atualizando userlist.txt do PgBouncer..."
bash "${SCRIPT_DIR}/rotate_credentials.sh" --generate-userlist

log ""
log "=== Database '${DB_NAME}' provisionado com sucesso! ==="
