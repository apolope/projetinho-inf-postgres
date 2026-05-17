-- =============================================================
--  30_audit.sql — Infraestrutura de Auditoria (LGPD)
--  Executado no banco api_db onde estão os dados dos usuários
--
--  Implementa:
--    1. Tabela audit_log com registro de alterações em dados pessoais
--    2. Função de trigger genérica para capturar INSERT/UPDATE/DELETE
--    3. Função anonymize_user() para direito ao esquecimento (Art. 18, LGPD)
--    4. View materializada para relatório de retenção de dados
--    5. Event trigger para auditoria de DDL (mudanças de schema)
-- =============================================================

-- Conecta no api_db para criar os objetos de auditoria
\connect api_db

-- ─── Schema de auditoria ──────────────────────────────────────
CREATE SCHEMA IF NOT EXISTS audit;
COMMENT ON SCHEMA audit IS 'Infraestrutura de auditoria LGPD';

-- ─── 1. Tabela de log de auditoria ───────────────────────────
CREATE TABLE IF NOT EXISTS audit.audit_log (
    id             BIGSERIAL      PRIMARY KEY,
    schema_name    TEXT           NOT NULL,
    table_name     TEXT           NOT NULL,
    operation      TEXT           NOT NULL CHECK (operation IN ('INSERT', 'UPDATE', 'DELETE', 'DDL')),
    record_id      TEXT,                      -- PK do registro afetado (qualquer tipo)
    changed_by     TEXT           NOT NULL DEFAULT current_user,
    changed_at     TIMESTAMPTZ    NOT NULL DEFAULT NOW(),
    old_data       JSONB,                     -- dados anteriores (UPDATE/DELETE)
    new_data       JSONB,                     -- dados novos (INSERT/UPDATE)
    -- Rastreabilidade: qual aplicação fez a mudança
    app_name       TEXT           DEFAULT current_setting('application_name', true),
    client_addr    INET           DEFAULT inet_client_addr(),
    session_id     TEXT           DEFAULT pg_backend_pid()::TEXT
);

COMMENT ON TABLE audit.audit_log IS
    'Log de alterações em tabelas com dados pessoais. Base legal: art. 37 LGPD.';
COMMENT ON COLUMN audit.audit_log.record_id IS
    'PK do registro afetado, convertida para texto para tipagem genérica.';
COMMENT ON COLUMN audit.audit_log.old_data IS
    'Estado anterior do registro. Dados pessoais serão anonimizados após prazo de retenção.';

-- Índices para queries frequentes de auditoria
CREATE INDEX IF NOT EXISTS idx_audit_log_table_op
    ON audit.audit_log (table_name, operation, changed_at DESC);

CREATE INDEX IF NOT EXISTS idx_audit_log_record_id
    ON audit.audit_log (record_id, table_name);

CREATE INDEX IF NOT EXISTS idx_audit_log_changed_at
    ON audit.audit_log (changed_at DESC);

-- Particionamento por mês seria ideal para tabelas grandes,
-- mas deixamos simples para o MVP. Ver RUNBOOK.md para migração.

-- ─── 2. Função trigger genérica de auditoria ─────────────────
CREATE OR REPLACE FUNCTION audit.log_changes()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER  -- roda com permissões do definer (postgres), não do caller
SET search_path = audit, public
AS $$
DECLARE
    record_id_val TEXT;
    old_json      JSONB;
    new_json      JSONB;
BEGIN
    -- Extrai o ID do registro (coluna 'id' por convenção)
    CASE TG_OP
        WHEN 'DELETE' THEN
            record_id_val := OLD.id::TEXT;
            old_json      := to_jsonb(OLD);
            new_json      := NULL;
        WHEN 'UPDATE' THEN
            record_id_val := NEW.id::TEXT;
            old_json      := to_jsonb(OLD);
            new_json      := to_jsonb(NEW);
        WHEN 'INSERT' THEN
            record_id_val := NEW.id::TEXT;
            old_json      := NULL;
            new_json      := to_jsonb(NEW);
        ELSE
            RETURN NULL;
    END CASE;

    INSERT INTO audit.audit_log (
        schema_name, table_name, operation,
        record_id, old_data, new_data
    ) VALUES (
        TG_TABLE_SCHEMA, TG_TABLE_NAME, TG_OP,
        record_id_val, old_json, new_json
    );

    RETURN NULL;  -- AFTER trigger, valor retornado é ignorado
END;
$$;

COMMENT ON FUNCTION audit.log_changes() IS
    'Trigger function genérica. Adicione a qualquer tabela com dados pessoais.
     Exemplo: CREATE TRIGGER audit_users AFTER INSERT OR UPDATE OR DELETE
              ON public.users FOR EACH ROW EXECUTE FUNCTION audit.log_changes();';

-- ─── 3. Função anonymize_user — Direito ao Esquecimento ──────
-- Art. 18, IV e VI da LGPD: titular pode solicitar anonimização ou exclusão
CREATE OR REPLACE FUNCTION audit.anonymize_user(
    p_user_id UUID,
    p_reason  TEXT DEFAULT 'Solicitação do titular (Art. 18 LGPD)'
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, audit
AS $$
DECLARE
    v_result JSONB;
    v_tables TEXT[];
    v_table  TEXT;
BEGIN
    -- Registra a solicitação de anonimização antes de executar
    INSERT INTO audit.audit_log (
        schema_name, table_name, operation, record_id, new_data
    ) VALUES (
        'audit', 'anonymize_request', 'INSERT',
        p_user_id::TEXT,
        jsonb_build_object(
            'user_id', p_user_id,
            'reason', p_reason,
            'requested_at', NOW()
        )
    );

    -- ── Anonimiza na tabela users (adapte aos seus campos reais) ──
    -- Substitui dados pessoais por valores irreversíveis
    UPDATE public.users
    SET
        full_name        = 'Usuário Anonimizado',
        email            = 'anonimizado-' || gen_random_uuid() || '@anonimizado.invalid',
        phone            = NULL,
        cpf              = NULL,
        birth_date       = NULL,
        profile_picture  = NULL,
        bio              = NULL,
        -- Mantém o ID e timestamps para integridade referencial
        -- Mantém is_active = false para evitar re-cadastro
        is_active        = false,
        anonymized_at    = NOW(),
        anonymization_reason = p_reason
    WHERE id = p_user_id
      AND anonymized_at IS NULL;  -- impede dupla anonimização

    GET DIAGNOSTICS v_result = ROW_COUNT;

    -- Remove dados de sessão e tokens ativos
    DELETE FROM public.user_sessions WHERE user_id = p_user_id;
    DELETE FROM public.oauth_tokens WHERE user_id = p_user_id;

    -- Registra conclusão
    v_result := jsonb_build_object(
        'status', 'success',
        'user_id', p_user_id,
        'anonymized_at', NOW(),
        'reason', p_reason
    );

    -- Log final de auditoria
    INSERT INTO audit.audit_log (
        schema_name, table_name, operation, record_id, new_data
    ) VALUES (
        'audit', 'anonymize_completed', 'INSERT',
        p_user_id::TEXT, v_result
    );

    RETURN v_result;

EXCEPTION WHEN OTHERS THEN
    -- Log do erro e re-raise para que o caller possa tratar
    INSERT INTO audit.audit_log (
        schema_name, table_name, operation, record_id, new_data
    ) VALUES (
        'audit', 'anonymize_error', 'INSERT',
        p_user_id::TEXT,
        jsonb_build_object('error', SQLERRM, 'user_id', p_user_id)
    );
    RAISE;
END;
$$;

COMMENT ON FUNCTION audit.anonymize_user(UUID, TEXT) IS
    'Anonimiza todos os dados pessoais de um usuário por ID.
     Chamada pelo endpoint DELETE /api/v1/users/{id} ou pelo script de DPO.
     Retorna JSONB com status e timestamp da operação.';

-- ─── 4. View de relatório de retenção de dados ───────────────
-- Auxilia o DPO a identificar dados pessoais e verificar conformidade
CREATE MATERIALIZED VIEW IF NOT EXISTS audit.data_retention_report AS
SELECT
    t.table_schema                             AS schema_name,
    t.table_name,
    (SELECT COUNT(*) FROM information_schema.columns c
     WHERE c.table_schema = t.table_schema
       AND c.table_name   = t.table_name)      AS total_columns,
    -- Contagem de registros aproximada (rápida, sem FULL SCAN)
    (SELECT reltuples::BIGINT
     FROM pg_class
     WHERE oid = (t.table_schema||'.'||t.table_name)::regclass
    )                                           AS approx_row_count,
    -- Tamanho em disco
    pg_size_pretty(
        pg_total_relation_size(
            (t.table_schema||'.'||t.table_name)::regclass
        )
    )                                           AS table_size,
    -- Último INSERT/UPDATE (requer track_commit_timestamp = on)
    NOW()                                       AS report_generated_at
FROM information_schema.tables t
WHERE t.table_schema NOT IN ('pg_catalog', 'information_schema', 'audit', 'topology')
  AND t.table_type = 'BASE TABLE'
ORDER BY t.table_schema, t.table_name
WITH NO DATA;

COMMENT ON MATERIALIZED VIEW audit.data_retention_report IS
    'Inventário de tabelas para conformidade LGPD. Atualizar mensalmente:
     REFRESH MATERIALIZED VIEW audit.data_retention_report;';

-- Cria índice para refresh eficiente
CREATE UNIQUE INDEX IF NOT EXISTS idx_retention_report_pk
    ON audit.data_retention_report (schema_name, table_name);

-- ─── 5. Event trigger: auditoria de DDL ──────────────────────
-- Qualquer ALTER TABLE, DROP TABLE, CREATE TABLE é registrado
CREATE OR REPLACE FUNCTION audit.log_ddl_event()
RETURNS event_trigger
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
    obj record;
BEGIN
    FOR obj IN SELECT * FROM pg_event_trigger_ddl_commands() LOOP
        -- pg_event_trigger_ddl_commands() returns NULL schema_name for some commands (e.g. GRANT)
        CONTINUE WHEN obj.schema_name IS NULL AND obj.object_identity IS NULL;
        INSERT INTO audit.audit_log (
            schema_name, table_name, operation, new_data
        ) VALUES (
            COALESCE(obj.schema_name, ''),
            COALESCE(obj.object_identity, ''),
            'DDL',
            jsonb_build_object(
                'command_tag', obj.command_tag,
                'object_type', obj.object_type,
                'object_identity', obj.object_identity,
                'ddl_by', current_user,
                'ddl_at', NOW()
            )
        );
    END LOOP;
END;
$$;

CREATE EVENT TRIGGER audit_ddl_trigger
    ON ddl_command_end
    EXECUTE FUNCTION audit.log_ddl_event();

COMMENT ON EVENT TRIGGER audit_ddl_trigger IS
    'Registra todas as alterações de schema (DDL) na tabela audit.audit_log.
     Fundamental para rastreabilidade em ambientes com múltiplos operadores.';

-- ─── Permissões no schema audit ──────────────────────────────
REVOKE ALL ON SCHEMA audit FROM PUBLIC;
GRANT USAGE ON SCHEMA audit TO postgres;
GRANT SELECT ON ALL TABLES IN SCHEMA audit TO postgres;
-- api_owner precisa de USAGE + EXECUTE para criar triggers que referenciam audit.log_changes()
GRANT USAGE ON SCHEMA audit TO api_owner;
GRANT EXECUTE ON FUNCTION audit.log_changes() TO api_owner;
