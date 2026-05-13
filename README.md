# postgres-infra

Infraestrutura como Código para a camada de banco de dados da plataforma
**Monumentos Públicos** — PostgreSQL 16 + PostGIS, PgBouncer, pgBackRest e observabilidade.

---

## O que este repositório faz (2 minutos)

| Componente         | Função                                                          |
|--------------------|-----------------------------------------------------------------|
| **PostgreSQL 16**  | Banco principal com PostGIS 3.4 para dados geoespaciais        |
| **PgBouncer**      | Pool de conexões (1000 clientes → 25 conexões reais por banco) |
| **pgBackRest**     | Backup incremental + PITR para Cloudflare R2 e Backblaze B2   |
| **postgres_exporter** | Métricas Prometheus + dashboard Grafana pré-configurado    |
| **Init SQL**       | Roles, databases, extensões e auditoria LGPD prontos           |
| **Scripts**        | Backup, restore, rotação de credenciais, healthcheck           |

**O que este repositório NÃO faz**: migrations de schema das aplicações.
Cada app (Spring Boot, Authentik, etc.) gerencia as suas próprias.

---

## Quickstart (10 minutos)

```bash
# 1. Clone e configure
git clone https://github.com/seu-usuario/postgres-infra.git
cd postgres-infra
cp .env.example .env
# Edite .env com suas senhas de desenvolvimento

# 2. Rede Docker compartilhada
docker network create postgres-net

# 3. PostgreSQL (com PostGIS + init automático)
docker compose --env-file .env -f docker/postgres/docker-compose.yml up -d --build

# 4. Gera userlist do PgBouncer e sobe o pool
bash scripts/rotate_credentials.sh --generate-userlist
docker compose --env-file .env -f docker/pgbouncer/docker-compose.yml up -d --build

# 5. Healthcheck
bash scripts/healthcheck.sh --verbose
```

Para detalhes, veja → [`docs/ONBOARDING.md`](docs/ONBOARDING.md)

---

## Arquitetura

```
  Aplicações (Spring Boot · Authentik · GlitchTip · Metabase)
       │ (JDBC / PSQL — porta 6432)
       ▼
  ┌──────────────────────────┐
  │       PgBouncer          │  pool_mode=transaction
  │   max_client_conn=1000   │  default_pool_size=25
  └────────────┬─────────────┘
               │ (porta 5432, interna)
               ▼
  ┌──────────────────────────┐
  │    PostgreSQL 16          │  32GB RAM · 8 vCPU · SSD
  │    + PostGIS 3.4          │  shared_buffers=8GB
  │    + pg_stat_statements   │  max_connections=200
  └─────┬───────────┬─────────┘
        │           │
   WAL archive    métricas
        │           │
  ┌─────▼──────┐  ┌─▼───────────────┐
  │ pgBackRest │  │ postgres_exporter│
  └──┬──────┬──┘  └────────┬────────┘
     │      │              │
  ┌──▼──┐ ┌─▼──┐   ┌───────▼────────┐
  │ R2  │ │ B2 │   │ Prometheus     │
  │(hot)│ │(cold)  │ + Grafana      │
  └─────┘ └────┘   └────────────────┘
```

**Databases provisionados**:
- `api_db` — Spring Boot GraphQL (com PostGIS)
- `authentik_db` — Authentik OIDC
- `glitchtip_db` — GlitchTip error tracking
- `metabase_db` — Metabase BI

---

## Estrutura do Repositório

```
postgres-infra/
├── docker/
│   ├── postgres/          # PostgreSQL 16 + PostGIS + pgBackRest
│   ├── pgbouncer/         # Pool de conexões
│   └── pgbackrest/        # Scheduler de backup (cron)
├── exporters/
│   └── postgres_exporter/ # Métricas Prometheus + queries customizadas
├── init/
│   ├── 00_extensions.sql  # PostGIS, pg_stat_statements, uuid-ossp
│   ├── 10_roles.sh        # Roles com menor privilégio
│   ├── 20_databases.sh    # Databases e permissões
│   └── 30_audit.sql       # Auditoria LGPD (triggers, anonymize_user)
├── scripts/               # backup_now, restore, verify, rotate, healthcheck
├── migrations/            # README explicando responsabilidade das apps
├── monitoring/
│   ├── prometheus_rules.yaml  # Alertas
│   └── grafana_dashboard.json # Dashboard importável
├── docs/
│   ├── ARCHITECTURE.md    # Diagrama e decisões
│   ├── BACKUP_RECOVERY.md # RTO/RPO e procedimentos
│   ├── SECURITY.md        # Hardening e threat model
│   ├── LGPD.md            # Conformidade com a LGPD
│   ├── ONBOARDING.md      # Como rodar localmente
│   └── RUNBOOK.md         # Operação e troubleshooting
└── .github/workflows/     # lint.yml + validate.yml
```

---

## Documentos de Operação

| Documento | Quando consultar |
|-----------|-----------------|
| [`docs/ONBOARDING.md`](docs/ONBOARDING.md) | Setup inicial, dev local |
| [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | Entender o design |
| [`docs/BACKUP_RECOVERY.md`](docs/BACKUP_RECOVERY.md) | Restore, PITR, verificação |
| [`docs/SECURITY.md`](docs/SECURITY.md) | Hardening, rotação de credenciais |
| [`docs/LGPD.md`](docs/LGPD.md) | Conformidade, direito ao esquecimento |
| [`docs/RUNBOOK.md`](docs/RUNBOOK.md) | Troubleshooting, manutenção |

---

## Scripts principais

```bash
bash scripts/healthcheck.sh         # Smoke test de todo o stack
bash scripts/backup_now.sh --type full   # Backup full manual
bash scripts/backup_now.sh          # Backup incremental
bash scripts/restore.sh --list      # Lista backups disponíveis
bash scripts/restore.sh --target "2026-05-12 14:30:00+00"  # PITR
bash scripts/verify_backups.sh      # Valida integridade dos backups
bash scripts/rotate_credentials.sh  # Rotaciona senhas de todos os roles
bash scripts/create_database.sh --name newapp_db --owner newapp_owner
```

---

## Contribuindo

1. Crie um branch: `git checkout -b feat/minha-mudanca`
2. Faça suas alterações seguindo [Conventional Commits](https://www.conventionalcommits.org/)
3. Execute os lints localmente: `shellcheck scripts/*.sh && hadolint docker/*/Dockerfile`
4. Abra um PR para `main` — os workflows de lint e validate rodam automaticamente
5. Após aprovação, merge com squash

**Branch `main` é protegida** — PRs com review obrigatório.
**Tags para cada deploy**: `git tag -a v1.0.1 -m "fix: corrige config pgbouncer"`

---

## Versão atual: 0.1.0

Veja o histórico completo em [`CHANGELOG.md`](CHANGELOG.md).

---

## Licença

MIT — veja `LICENSE` para detalhes.
