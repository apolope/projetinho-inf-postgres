#!/bin/bash
# =============================================================
#  20_databases.sh — Criação de databases e permissões
#  Executado pelo entrypoint do Postgres na primeira inicialização
#
#  Cada serviço tem seu próprio database isolado.
#  O owner é a role dedicada da aplicação.
#  Permissões são concedidas com o princípio do menor privilégio.
# =============================================================
set -euo pipefail

# ─── Função auxiliar: cria database se não existir ────────────
create_db_if_not_exists() {
    local dbname="$1"
    local owner="$2"
    local encoding="${3:-UTF8}"
    # Usa C.UTF-8 (padrão do cluster PostgreSQL na imagem postgis/postgis).
    # Para pt_BR.UTF-8, instale o locale na imagem e ajuste este default.
    # Nota: o encoding UTF8 garante suporte completo a caracteres portugueses.
    local locale="${4:-C.UTF-8}"

    # createdb é idempotente via verificação prévia
    psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres \
        -c "SELECT 1 FROM pg_database WHERE datname = '${dbname}'" \
        | grep -q 1 && {
            echo "[20_databases.sh] Database '${dbname}' já existe, pulando."
            return 0
        }

    createdb --username "$POSTGRES_USER" \
        --owner="${owner}" \
        --encoding="${encoding}" \
        --lc-collate="${locale}" \
        --lc-ctype="${locale}" \
        --template=template0 \
        "${dbname}"

    echo "[20_databases.sh] Database '${dbname}' criada com owner '${owner}'."
}

# ─── Cria os databases ────────────────────────────────────────
create_db_if_not_exists "${POSTGRES_API_DB}"       "${POSTGRES_API_USER}"
create_db_if_not_exists "${POSTGRES_AUTHENTIK_DB}" "${POSTGRES_AUTHENTIK_USER}"
create_db_if_not_exists "${POSTGRES_GLITCHTIP_DB}" "${POSTGRES_GLITCHTIP_USER}"
create_db_if_not_exists "${POSTGRES_METABASE_DB}"  "${POSTGRES_METABASE_USER}"
create_db_if_not_exists "${POSTGRES_MEDIA_DB}"     "${POSTGRES_MEDIA_USER}"
create_db_if_not_exists "${POSTGRES_USUARIO_DB}"   "${POSTGRES_USUARIO_USER}"

# ─── API database: PostGIS + extensões de negócio ────────────
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" \
     --dbname "${POSTGRES_API_DB}" <<-EOSQL

    -- PostGIS: dados geoespaciais dos monumentos
    CREATE EXTENSION IF NOT EXISTS postgis;
    CREATE EXTENSION IF NOT EXISTS postgis_topology;
    CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
    CREATE EXTENSION IF NOT EXISTS pg_trgm;
    CREATE EXTENSION IF NOT EXISTS pg_stat_statements;
    CREATE EXTENSION IF NOT EXISTS pgcrypto;

    -- Garante que o owner tem todos os privilégios no seu schema
    GRANT ALL PRIVILEGES ON DATABASE ${POSTGRES_API_DB} TO ${POSTGRES_API_USER};
    ALTER DATABASE ${POSTGRES_API_DB} OWNER TO ${POSTGRES_API_USER};

    -- Configura o search_path padrão
    ALTER DATABASE ${POSTGRES_API_DB} SET search_path TO public, topology;

    -- Role read-only: acesso SELECT em todos os schemas presentes e futuros
    -- Nota: o ALTER DEFAULT PRIVILEGES garante futuras tabelas também
    GRANT CONNECT ON DATABASE ${POSTGRES_API_DB} TO ${POSTGRES_API_READONLY_USER};
    GRANT USAGE ON SCHEMA public TO ${POSTGRES_API_READONLY_USER};
    GRANT SELECT ON ALL TABLES IN SCHEMA public TO ${POSTGRES_API_READONLY_USER};
    ALTER DEFAULT PRIVILEGES FOR ROLE ${POSTGRES_API_USER} IN SCHEMA public
        GRANT SELECT ON TABLES TO ${POSTGRES_API_READONLY_USER};
    ALTER DEFAULT PRIVILEGES FOR ROLE ${POSTGRES_API_USER} IN SCHEMA public
        GRANT SELECT ON SEQUENCES TO ${POSTGRES_API_READONLY_USER};

    -- Metabase pode ler o api_db via role read-only
    GRANT ${POSTGRES_API_READONLY_USER} TO ${POSTGRES_METABASE_USER};

EOSQL

# ─── Authentik database ───────────────────────────────────────
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" \
     --dbname "${POSTGRES_AUTHENTIK_DB}" <<-EOSQL

    CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
    CREATE EXTENSION IF NOT EXISTS pg_stat_statements;

    GRANT ALL PRIVILEGES ON DATABASE ${POSTGRES_AUTHENTIK_DB} TO ${POSTGRES_AUTHENTIK_USER};
    ALTER DATABASE ${POSTGRES_AUTHENTIK_DB} OWNER TO ${POSTGRES_AUTHENTIK_USER};

EOSQL

# ─── GlitchTip database ──────────────────────────────────────
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" \
     --dbname "${POSTGRES_GLITCHTIP_DB}" <<-EOSQL

    CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
    CREATE EXTENSION IF NOT EXISTS pg_stat_statements;

    GRANT ALL PRIVILEGES ON DATABASE ${POSTGRES_GLITCHTIP_DB} TO ${POSTGRES_GLITCHTIP_USER};
    ALTER DATABASE ${POSTGRES_GLITCHTIP_DB} OWNER TO ${POSTGRES_GLITCHTIP_USER};

EOSQL

# ─── Metabase database ───────────────────────────────────────
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" \
     --dbname "${POSTGRES_METABASE_DB}" <<-EOSQL

    CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

    GRANT ALL PRIVILEGES ON DATABASE ${POSTGRES_METABASE_DB} TO ${POSTGRES_METABASE_USER};
    ALTER DATABASE ${POSTGRES_METABASE_DB} OWNER TO ${POSTGRES_METABASE_USER};

EOSQL

# ─── media_db database ───────────────────────────────────────
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" \
     --dbname "${POSTGRES_MEDIA_DB}" <<-EOSQL

    CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
    CREATE EXTENSION IF NOT EXISTS pg_stat_statements;

    GRANT ALL PRIVILEGES ON DATABASE ${POSTGRES_MEDIA_DB} TO ${POSTGRES_MEDIA_USER};
    ALTER DATABASE ${POSTGRES_MEDIA_DB} OWNER TO ${POSTGRES_MEDIA_USER};

EOSQL

# ─── usuario_db database ─────────────────────────────────────
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" \
     --dbname "${POSTGRES_USUARIO_DB}" <<-EOSQL

    CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
    CREATE EXTENSION IF NOT EXISTS pg_stat_statements;

    GRANT ALL PRIVILEGES ON DATABASE ${POSTGRES_USUARIO_DB} TO ${POSTGRES_USUARIO_USER};
    ALTER DATABASE ${POSTGRES_USUARIO_DB} OWNER TO ${POSTGRES_USUARIO_USER};

EOSQL

# ─── Revoga privilégios públicos desnecessários ───────────────
# Por padrão, o Postgres concede CONNECT ao role PUBLIC.
# Revogamos e concedemos apenas para os owners corretos.
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres <<-EOSQL

    REVOKE CONNECT ON DATABASE ${POSTGRES_API_DB}       FROM PUBLIC;
    REVOKE CONNECT ON DATABASE ${POSTGRES_AUTHENTIK_DB} FROM PUBLIC;
    REVOKE CONNECT ON DATABASE ${POSTGRES_GLITCHTIP_DB} FROM PUBLIC;
    REVOKE CONNECT ON DATABASE ${POSTGRES_METABASE_DB}  FROM PUBLIC;
    REVOKE CONNECT ON DATABASE ${POSTGRES_MEDIA_DB}     FROM PUBLIC;
    REVOKE CONNECT ON DATABASE ${POSTGRES_USUARIO_DB}   FROM PUBLIC;

    -- Garante conectividade para o exporter em todos os bancos
    GRANT CONNECT ON DATABASE ${POSTGRES_API_DB}       TO ${POSTGRES_EXPORTER_USER};
    GRANT CONNECT ON DATABASE ${POSTGRES_AUTHENTIK_DB} TO ${POSTGRES_EXPORTER_USER};
    GRANT CONNECT ON DATABASE ${POSTGRES_GLITCHTIP_DB} TO ${POSTGRES_EXPORTER_USER};
    GRANT CONNECT ON DATABASE ${POSTGRES_METABASE_DB}  TO ${POSTGRES_EXPORTER_USER};
    GRANT CONNECT ON DATABASE ${POSTGRES_MEDIA_DB}     TO ${POSTGRES_EXPORTER_USER};
    GRANT CONNECT ON DATABASE ${POSTGRES_USUARIO_DB}   TO ${POSTGRES_EXPORTER_USER};

    GRANT USAGE ON SCHEMA public TO ${POSTGRES_EXPORTER_USER};

EOSQL

echo "[20_databases.sh] Databases e permissões configuradas com sucesso."
