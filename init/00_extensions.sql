-- =============================================================
--  00_extensions.sql — Extensões PostgreSQL
--  Executado pelo entrypoint do Postgres na primeira inicialização
--  no banco 'postgres' (banco padrão do init).
--
--  As extensões aqui ficam no banco 'postgres'.
--  Cada aplicação que precisar de postgis deve criá-la no seu
--  próprio banco (feito em 20_databases.sh).
-- =============================================================

-- Habilita rastreamento de estatísticas de queries (necessário para
-- o postgres_exporter e dashboards de slow queries)
CREATE EXTENSION IF NOT EXISTS pg_stat_statements;

-- Habilita geração de UUIDs (uuid_generate_v4() usada pela API)
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

-- Busca por similaridade de texto (útil para busca por nome de monumento)
CREATE EXTENSION IF NOT EXISTS pg_trgm;

-- Suporte a criptografia no banco (pgcrypto)
CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- Schema de monitoramento para metadados operacionais
-- (usado pelo postgres_exporter para backup_status)
CREATE SCHEMA IF NOT EXISTS monitoring;

-- Tabela de status de backup (atualizada pelo verify_backups.sh)
CREATE TABLE IF NOT EXISTS monitoring.backup_status (
    stanza             TEXT        NOT NULL,
    backup_type        TEXT        NOT NULL CHECK (backup_type IN ('full', 'diff', 'incr')),
    last_backup_at     TIMESTAMPTZ,
    last_backup_size_bytes BIGINT,
    last_verify_at     TIMESTAMPTZ,
    last_verify_ok     BOOLEAN,
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (stanza, backup_type)
);

COMMENT ON TABLE monitoring.backup_status IS
    'Metadados do último backup por tipo, atualizado pelo verify_backups.sh';

-- Seed inicial para que o exporter não falhe antes do primeiro backup
INSERT INTO monitoring.backup_status (stanza, backup_type)
VALUES
    ('main', 'full'),
    ('main', 'diff'),
    ('main', 'incr')
ON CONFLICT DO NOTHING;
