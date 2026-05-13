# LGPD — Lei Geral de Proteção de Dados

## Objetivo

Documenta o inventário de dados pessoais, as bases legais de tratamento,
a política de retenção e os procedimentos de exercício de direitos dos titulares,
conforme exigido pelo art. 37 e seguintes da Lei 13.709/2018 (LGPD).

## Pré-requisitos

- Leitura prévia de `docs/ARCHITECTURE.md`
- Acesso ao banco `api_db` como administrador

---

## 1. Inventário de Dados Pessoais

### Tabela `public.users` (api_db)

| Coluna            | Dado pessoal?    | Sensível? | Base legal          | Retenção          |
|-------------------|-----------------|-----------|---------------------|-------------------|
| `id`              | Não (UUID)      | —         | —                   | Permanente        |
| `full_name`       | **Sim**         | Não       | Execução de contrato (art. 7, V) | Conta ativa + 5 anos |
| `email`           | **Sim**         | Não       | Execução de contrato | Conta ativa + 5 anos |
| `phone`           | **Sim**         | Não       | Consentimento (art. 7, I) | Conta ativa |
| `cpf`             | **Sim**         | Não       | Obrigação legal (art. 7, II) | 5 anos após encerramento |
| `birth_date`      | **Sim**         | Não       | Execução de contrato | Conta ativa |
| `profile_picture` | **Sim**         | Não       | Consentimento | Conta ativa |
| `bio`             | Sim (autoria)   | Não       | Legítimo interesse (art. 7, IX) | Conta ativa |
| `location_*`      | **Sim**         | **Sim**   | Consentimento explícito (art. 11, I) | Conta ativa |
| `is_active`       | Não             | —         | —                   | Permanente        |
| `created_at`      | Não             | —         | —                   | Permanente        |
| `anonymized_at`   | Não             | —         | —                   | Permanente        |

### Tabela `public.user_sessions` (api_db)

| Coluna       | Dado pessoal? | Base legal                        | Retenção   |
|-------------|--------------|-----------------------------------|------------|
| `user_id`   | Referência   | Execução de contrato              | 90 dias    |
| `ip_address`| **Sim**      | Obrigação legal (Marco Civil, art. 15) | 6 meses |
| `user_agent`| **Sim**      | Legítimo interesse (segurança)    | 90 dias    |

### Outras tabelas sem dados pessoais

`monuments`, `categories`, `media`, `comments` (se anonimizados) — não contêm dados que identifiquem diretamente uma pessoa física.

---

## 2. Fluxo de Tratamento de Dados

```
Usuário cadastra-se na plataforma
    → API persiste em api_db (api_owner)
    → Trigger audit.log_changes() registra em audit.audit_log
    → Dados ficam na retenção definida acima

Usuário solicita exclusão (Art. 18, IV LGPD)
    → API recebe DELETE /api/v1/users/{id}
    → Chama audit.anonymize_user(user_id)
    → Dados pessoais substituídos por valores irreversíveis
    → Registro de anonimização criado em audit.audit_log
    → Sessões e tokens revogados imediatamente
```

---

## 3. Direitos dos Titulares (Art. 18 LGPD)

### 3.1 Direito de Acesso (Art. 18, I)

O titular pode solicitar seus dados via endpoint da API:

```bash
GET /api/v1/users/me/data-export
# Retorna JSON com todos os dados pessoais do usuário
```

Na camada de banco, execute:
```sql
SELECT row_to_json(u.*) AS dados_pessoais
FROM public.users u
WHERE id = '<user_uuid>';

-- Histórico de atividades (audit)
SELECT operation, changed_at, new_data
FROM audit.audit_log
WHERE record_id = '<user_uuid>'
ORDER BY changed_at;
```

### 3.2 Direito à Anonimização/Exclusão (Art. 18, IV e VI)

```sql
-- Via função de banco (chamada pela API ou pelo DPO manualmente)
SELECT audit.anonymize_user(
    '<user_uuid>'::uuid,
    'Solicitação de exclusão via portal — ticket #12345'
);
```

```bash
# Via script (para o DPO sem acesso à API)
docker exec postgres psql -U postgres -d api_db -c \
  "SELECT audit.anonymize_user('<user_uuid>'::uuid, 'Solicitação DPO');"
```

### 3.3 Direito à Portabilidade (Art. 18, V)

```sql
-- Exporta dados em formato estruturado (JSON)
\COPY (
    SELECT
        u.full_name, u.email, u.phone, u.bio, u.created_at,
        (SELECT json_agg(json_build_object('monument_id', m.id, 'title', m.title))
         FROM public.monuments m WHERE m.created_by = u.id) AS monuments_created
    FROM public.users u
    WHERE u.id = '<user_uuid>'
) TO '/tmp/user_data_export.json' CSV HEADER;
```

---

## 4. Política de Retenção

| Tipo de dado        | Retenção                  | Ação ao expirar              |
|---------------------|---------------------------|------------------------------|
| Dados de conta      | Conta ativa + 5 anos      | `audit.anonymize_user()`     |
| Logs de sessão      | 90 dias                   | DELETE automático (cron)     |
| IP de acesso        | 6 meses                   | DELETE automático (cron)     |
| Audit log           | 5 anos                    | Arquivamento em cold storage |
| Backup criptografado| 3 meses (pgBackRest)      | Expiração automática         |

### Job de expiração automática (recomendado)

Adicione ao crontab ou via pg_cron:

```sql
-- Exemplo de cleanup de sessões (rodar diariamente)
DELETE FROM public.user_sessions
WHERE created_at < NOW() - INTERVAL '90 days';

-- Cleanup de IPs de acesso
DELETE FROM public.user_sessions
WHERE ip_address IS NOT NULL
  AND created_at < NOW() - INTERVAL '6 months';
```

---

## 5. Relatório de Retenção (DPO)

```sql
-- Atualiza e consulta o relatório de inventário de tabelas
REFRESH MATERIALIZED VIEW audit.data_retention_report;

SELECT schema_name, table_name, approx_row_count, table_size
FROM audit.data_retention_report
ORDER BY schema_name, table_name;
```

---

## 6. Incidentes de Segurança (Art. 48 LGPD)

Se houver vazamento de dados:
1. Identificar o escopo: quais tabelas e usuários foram afetados
2. Preservar evidências: não apagar logs do Docker nem do audit_log
3. Notificar a ANPD em até 72h: [gov.br/anpd](https://www.gov.br/anpd/)
4. Notificar os titulares afetados diretamente por e-mail
5. Registrar o incidente no sistema de gestão de incidentes (GlitchTip)

Consulta de usuários afetados em um intervalo de comprometimento:

```sql
SELECT DISTINCT record_id AS user_id, MIN(changed_at) AS first_affected
FROM audit.audit_log
WHERE changed_at BETWEEN '<inicio>'::timestamptz AND '<fim>'::timestamptz
  AND table_name = 'users'
GROUP BY record_id;
```

---

## Referências

- [Lei 13.709/2018 — LGPD](https://www.planalto.gov.br/ccivil_03/_ato2015-2018/2018/lei/l13709.htm)
- [ANPD — Autoridade Nacional de Proteção de Dados](https://www.gov.br/anpd/)
- [Guia de Boas Práticas para Pequenas Empresas — ANPD](https://www.gov.br/anpd/pt-br/assuntos/noticias/guia_boas_praticas_microempresas.pdf)
