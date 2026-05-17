#!/bin/bash
# =============================================================
#  10_roles.sh — Criação de roles PostgreSQL
#  Executado pelo entrypoint do Postgres na primeira inicialização
#
#  Princípio do menor privilégio:
#    - Nenhuma role tem SUPERUSER ou CREATEDB
#    - Cada aplicação tem seu próprio role owner
#    - Role read-only separado para analytics (Metabase)
#    - postgres_exporter com permissões mínimas de monitoramento
# =============================================================
set -euo pipefail

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres <<-EOSQL

    -- ─── Role base: sem login, para herança ───────────────────
    -- Agrupa permissões comuns; roles de aplicação herdam daqui
    DO \$\$ BEGIN
        IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'app_base') THEN
            CREATE ROLE app_base NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE;
        END IF;
    END \$\$;

    -- ─── API (Spring Boot GraphQL) ────────────────────────────
    DO \$\$ BEGIN
        IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${POSTGRES_API_USER}') THEN
            CREATE ROLE ${POSTGRES_API_USER}
                LOGIN
                PASSWORD '${POSTGRES_API_PASSWORD}'
                NOSUPERUSER NOCREATEDB NOCREATEROLE
                CONNECTION LIMIT 50
                IN ROLE app_base;
        ELSE
            ALTER ROLE ${POSTGRES_API_USER} PASSWORD '${POSTGRES_API_PASSWORD}';
        END IF;
    END \$\$;

    DO \$\$ BEGIN
        IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${POSTGRES_API_READONLY_USER}') THEN
            CREATE ROLE ${POSTGRES_API_READONLY_USER}
                LOGIN
                PASSWORD '${POSTGRES_API_READONLY_PASSWORD}'
                NOSUPERUSER NOCREATEDB NOCREATEROLE
                CONNECTION LIMIT 10;
        ELSE
            ALTER ROLE ${POSTGRES_API_READONLY_USER} PASSWORD '${POSTGRES_API_READONLY_PASSWORD}';
        END IF;
    END \$\$;

    -- ─── Authentik (OIDC) ────────────────────────────────────
    DO \$\$ BEGIN
        IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${POSTGRES_AUTHENTIK_USER}') THEN
            CREATE ROLE ${POSTGRES_AUTHENTIK_USER}
                LOGIN
                PASSWORD '${POSTGRES_AUTHENTIK_PASSWORD}'
                NOSUPERUSER NOCREATEDB NOCREATEROLE
                CONNECTION LIMIT 20
                IN ROLE app_base;
        ELSE
            ALTER ROLE ${POSTGRES_AUTHENTIK_USER} PASSWORD '${POSTGRES_AUTHENTIK_PASSWORD}';
        END IF;
    END \$\$;

    -- ─── GlitchTip (error tracking) ──────────────────────────
    DO \$\$ BEGIN
        IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${POSTGRES_GLITCHTIP_USER}') THEN
            CREATE ROLE ${POSTGRES_GLITCHTIP_USER}
                LOGIN
                PASSWORD '${POSTGRES_GLITCHTIP_PASSWORD}'
                NOSUPERUSER NOCREATEDB NOCREATEROLE
                CONNECTION LIMIT 10
                IN ROLE app_base;
        ELSE
            ALTER ROLE ${POSTGRES_GLITCHTIP_USER} PASSWORD '${POSTGRES_GLITCHTIP_PASSWORD}';
        END IF;
    END \$\$;

    -- ─── Metabase (BI) ───────────────────────────────────────
    DO \$\$ BEGIN
        IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${POSTGRES_METABASE_USER}') THEN
            CREATE ROLE ${POSTGRES_METABASE_USER}
                LOGIN
                PASSWORD '${POSTGRES_METABASE_PASSWORD}'
                NOSUPERUSER NOCREATEDB NOCREATEROLE
                CONNECTION LIMIT 10
                IN ROLE app_base;
        ELSE
            ALTER ROLE ${POSTGRES_METABASE_USER} PASSWORD '${POSTGRES_METABASE_PASSWORD}';
        END IF;
    END \$\$;

    -- ─── srv-midia (gerenciamento de mídia) ─────────────────────
    DO \$\$ BEGIN
        IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${POSTGRES_MEDIA_USER}') THEN
            CREATE ROLE ${POSTGRES_MEDIA_USER}
                LOGIN
                PASSWORD '${POSTGRES_MEDIA_PASSWORD}'
                NOSUPERUSER NOCREATEDB NOCREATEROLE
                CONNECTION LIMIT 20
                IN ROLE app_base;
        ELSE
            ALTER ROLE ${POSTGRES_MEDIA_USER} PASSWORD '${POSTGRES_MEDIA_PASSWORD}';
        END IF;
    END \$\$;

    -- ─── srv-usuario (perfis e avaliações) ──────────────────────
    DO \$\$ BEGIN
        IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${POSTGRES_USUARIO_USER}') THEN
            CREATE ROLE ${POSTGRES_USUARIO_USER}
                LOGIN
                PASSWORD '${POSTGRES_USUARIO_PASSWORD}'
                NOSUPERUSER NOCREATEDB NOCREATEROLE
                CONNECTION LIMIT 30
                IN ROLE app_base;
        ELSE
            ALTER ROLE ${POSTGRES_USUARIO_USER} PASSWORD '${POSTGRES_USUARIO_PASSWORD}';
        END IF;
    END \$\$;

    -- ─── postgres_exporter (monitoramento) ───────────────────
    DO \$\$ BEGIN
        IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${POSTGRES_EXPORTER_USER}') THEN
            CREATE ROLE ${POSTGRES_EXPORTER_USER}
                LOGIN
                PASSWORD '${POSTGRES_EXPORTER_PASSWORD}'
                NOSUPERUSER NOCREATEDB NOCREATEROLE
                CONNECTION LIMIT 5;
        ELSE
            ALTER ROLE ${POSTGRES_EXPORTER_USER} PASSWORD '${POSTGRES_EXPORTER_PASSWORD}';
        END IF;
    END \$\$;

    -- Permissões mínimas para o exporter (pg_monitor é um role built-in do Postgres 10+)
    GRANT pg_monitor TO ${POSTGRES_EXPORTER_USER};
    GRANT pg_read_all_stats TO ${POSTGRES_EXPORTER_USER};

    -- Acesso ao pg_shadow para que o PgBouncer possa usar auth_query
    GRANT SELECT ON pg_shadow TO ${POSTGRES_EXPORTER_USER};

    -- Permite que o exporter atualize a tabela de status de backup
    GRANT USAGE ON SCHEMA monitoring TO ${POSTGRES_EXPORTER_USER};
    GRANT SELECT, INSERT, UPDATE ON monitoring.backup_status TO ${POSTGRES_EXPORTER_USER};

    -- ─── PgBouncer stats user ────────────────────────────────
    -- Necessário para auth_query e SHOW STATS via banco pgbouncer
    DO \$\$ BEGIN
        IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${PGBOUNCER_STATS_USER}') THEN
            CREATE ROLE ${PGBOUNCER_STATS_USER}
                LOGIN
                PASSWORD '${PGBOUNCER_STATS_PASSWORD}'
                NOSUPERUSER NOCREATEDB NOCREATEROLE
                CONNECTION LIMIT 5;
        ELSE
            ALTER ROLE ${PGBOUNCER_STATS_USER} PASSWORD '${PGBOUNCER_STATS_PASSWORD}';
        END IF;
    END \$\$;

    -- O stats user precisa ler pg_shadow para auth_query do pgbouncer
    GRANT SELECT ON pg_shadow TO ${PGBOUNCER_STATS_USER};

    COMMENT ON ROLE app_base IS 'Role base herdada por todas as roles de aplicação';
    COMMENT ON ROLE ${POSTGRES_API_USER} IS 'Owner do api_db — Spring Boot GraphQL';
    COMMENT ON ROLE ${POSTGRES_API_READONLY_USER} IS 'Acesso read-only ao api_db para analytics';
    COMMENT ON ROLE ${POSTGRES_AUTHENTIK_USER} IS 'Owner do authentik_db — Authentik OIDC';
    COMMENT ON ROLE ${POSTGRES_GLITCHTIP_USER} IS 'Owner do glitchtip_db — GlitchTip error tracking';
    COMMENT ON ROLE ${POSTGRES_METABASE_USER} IS 'Owner do metabase_db — Metabase BI';
    COMMENT ON ROLE ${POSTGRES_EXPORTER_USER} IS 'Monitoramento — postgres_exporter';
    COMMENT ON ROLE ${POSTGRES_MEDIA_USER} IS 'Owner do media_db — srv-midia';
    COMMENT ON ROLE ${POSTGRES_USUARIO_USER} IS 'Owner do usuario_db — srv-usuario';

EOSQL

echo "[10_roles.sh] Roles criadas com sucesso."
