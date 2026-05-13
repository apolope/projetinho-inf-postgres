# Segurança

## Objetivo

Descreve o modelo de ameaças, as decisões de hardening e o checklist de segurança
para a camada Postgres da plataforma de Monumentos Públicos.

## Pré-requisitos

Familiaridade com PostgreSQL security model e Docker networking.

---

## Threat Model (resumido)

| Ameaça                              | Mitigação                                          |
|-------------------------------------|----------------------------------------------------|
| Acesso direto à porta 5432          | Porta 5432 não exposta no host                     |
| Credenciais fracas ou vazadas       | SCRAM-SHA-256, senhas 32+ chars, .env não commitado|
| Conexão não-criptografada           | TLS obrigatório (ssl=on, ssl_min_protocol=TLSv1.2) |
| Escalada de privilégio via SQL      | Sem roles com SUPERUSER/CREATEDB exceto postgres   |
| Dados pessoais expostos em logs     | Auditoria no schema audit, não em logs de texto    |
| Backup não-criptografado no bucket  | AES-256-CBC em todos os backups                    |
| Corrupção silenciosa no disco       | page-level checksum no Postgres + pgBackRest verify|
| DDL não rastreado                   | Event trigger `audit_ddl_trigger`                  |
| SQL injection na aplicação          | Roles sem SUPERUSER; parameterized queries no ORM  |
| Acesso não autorizado ao bucket S3  | Chaves diferentes por repositório; rotação manual  |

---

## Configurações de Hardening

### PostgreSQL

```
# TLS — todos os clientes devem usar TLS
ssl = on
ssl_min_protocol_version = 'TLSv1.2'
ssl_ciphers = 'HIGH:!aNULL:!MD5:!RC4'

# pg_hba.conf — apenas redes Docker internas
host all all 0.0.0.0/0 reject   # ← rejeita tudo que não for rede interna

# Timeout de transações ociosas (evita sessões presas e consumo de conexões)
idle_in_transaction_session_timeout = 60000  # 60s (configurar via ALTER ROLE)

# Limite de conexões por role (no 10_roles.sh)
CREATE ROLE api_owner ... CONNECTION LIMIT 50;
```

### PgBouncer

- `auth_type = scram-sha-256`
- `server_tls_sslmode = require` (TLS obrigatório para conexão ao Postgres)
- `query_wait_timeout = 30` (previne fila infinita sob carga)
- `max_client_conn = 1000` (abaixo do limite do SO de sockets)

### Docker

- Nenhum container roda como `root` em produção (postgres usa uid 999, pgbouncer tem usuário dedicado)
- Porta 5432 não exposta para `0.0.0.0` — apenas via Docker network interna
- PgBouncer:6432 exposto apenas para a rede interna do Coolify
- Volumes de dados não compartilhados com containers de terceiros

---

## Gerenciamento de Credenciais

### Princípios

1. **Segredos no `.env`**, nunca no Git (`.gitignore` inclui `.env`)
2. **Senhas de 32+ caracteres** geradas com `/dev/urandom`
3. **SCRAM-SHA-256** para todas as autenticações (mais seguro que MD5)
4. **Uma role por aplicação** — comprometimento de uma aplicação não afeta as outras
5. **Nenhuma role com SUPERUSER** além do usuário `postgres` de administração

### Rotação de Credenciais

Rotacionar credenciais a cada 90 dias ou após suspeita de comprometimento:

```bash
# Rotaciona todas as roles de aplicação
bash scripts/rotate_credentials.sh

# Rotaciona apenas uma role específica
bash scripts/rotate_credentials.sh --role api_owner
```

Após a rotação:
1. Atualizar o `.env` do serviço correspondente
2. Reiniciar o serviço: `docker restart <serviço>`
3. Verificar conectividade: `bash scripts/healthcheck.sh`

### Credenciais do Bucket S3

As chaves R2/B2 não têm rotação automática. Rotacionar manualmente:
1. Criar nova chave no painel Cloudflare/Backblaze
2. Atualizar `PGBACKREST_REPO1_S3_KEY` e `PGBACKREST_REPO1_S3_KEY_SECRET` no `.env`
3. Reiniciar containers: `docker restart postgres pgbackrest`
4. Testar: `bash scripts/verify_backups.sh`
5. Revogar a chave antiga no painel

---

## Auditoria

Toda alteração em tabelas com dados pessoais é registrada automaticamente em `audit.audit_log`.

Verificar atividade suspeita:

```sql
-- Alterações recentes por usuário
SELECT changed_by, table_name, operation, changed_at
FROM audit.audit_log
WHERE changed_at > NOW() - INTERVAL '24 hours'
ORDER BY changed_at DESC;

-- DDL executado no último mês
SELECT * FROM audit.audit_log
WHERE operation = 'DDL'
  AND changed_at > NOW() - INTERVAL '30 days';

-- Quem acessou dados de um usuário específico
SELECT changed_by, operation, changed_at, old_data
FROM audit.audit_log
WHERE record_id = '<user_uuid>'
  AND table_name = 'users'
ORDER BY changed_at DESC;
```

---

## Checklist de Hardening (pré-produção)

- [ ] `.env` não está no repositório Git (`git status` não mostra `.env`)
- [ ] Todas as senhas têm ≥ 32 caracteres
- [ ] `pg_hba.conf` rejeita conexões de `0.0.0.0/0`
- [ ] Porta 5432 não está exposta no `docker ps --format '{{.Ports}}'`
- [ ] TLS funcionando: `openssl s_client -connect localhost:5432 -starttls postgres`
- [ ] `pg_stat_statements` instalado e coletando
- [ ] Event trigger DDL ativo: `SELECT * FROM pg_event_trigger;`
- [ ] Backup criptografado: `docker exec postgres pgbackrest info`
- [ ] Secret scanning configurado no GitHub (workflow lint.yml → gitleaks)
- [ ] Coolify não tem a VPS exposta diretamente sem firewall

---

## Referências

- [PostgreSQL Security](https://www.postgresql.org/docs/current/security.html)
- [OWASP: Database Security Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/Database_Security_Cheat_Sheet.html)
- `docs/LGPD.md` — conformidade com a LGPD
