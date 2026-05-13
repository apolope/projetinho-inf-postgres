# Arquitetura — Camada de Banco de Dados

## Objetivo

Descreve o design da camada de persistência da plataforma de Monumentos Públicos:
componentes, fluxos de dados, decisões arquiteturais e trade-offs.

## Pré-requisitos

- Docker e Docker Compose v2 instalados
- Familiaridade com PostgreSQL e Docker networking

---

## Diagrama de Arquitetura

```
┌──────────────────────────────────────────────────────────────────────┐
│                        VPS (Ubuntu 22.04)                            │
│                         Coolify + Docker                             │
│                                                                      │
│  ┌──────────┐  ┌──────────┐  ┌───────────┐  ┌──────────┐           │
│  │  Spring  │  │ Authentik│  │ GlitchTip │  │ Metabase │           │
│  │  Boot    │  │  OIDC    │  │  Errors   │  │  BI      │           │
│  └────┬─────┘  └────┬─────┘  └─────┬─────┘  └────┬─────┘           │
│       │              │              │              │                  │
│       └──────────────┴──────────────┴──────────────┘                 │
│                              │                                       │
│                    ┌─────────▼──────────┐                           │
│                    │    PgBouncer       │  ← pool_mode=transaction   │
│                    │   porta 6432       │    max_client_conn=1000    │
│                    └─────────┬──────────┘    default_pool_size=25   │
│                              │                                       │
│                    ┌─────────▼──────────┐                           │
│                    │  PostgreSQL 16     │  ← 32GB RAM / 8 vCPU      │
│                    │  + PostGIS 3.4     │    shared_buffers=8GB     │
│                    │  porta 5432        │    max_connections=200     │
│                    │  (não exposta)     │                           │
│                    └─────┬──────┬───────┘                           │
│                          │      │                                    │
│              ┌───────────┘      └──────────────┐                    │
│              │                                 │                    │
│   ┌──────────▼──────┐              ┌───────────▼──────┐            │
│   │  pgBackRest     │              │ postgres_exporter │            │
│   │  WAL archiving  │              │  porta 9187       │            │
│   │  + cron backup  │              └──────────┬────────┘            │
│   └──────────┬──────┘                        │                     │
│              │                                │                     │
│    ┌─────────┴──────────┐          ┌──────────▼────────┐           │
│    │  Cloudflare R2     │          │   Prometheus       │           │
│    │  (primário)        │          │   + AlertManager   │           │
│    └────────────────────┘          └──────────┬────────┘           │
│    ┌────────────────────┐                      │                    │
│    │  Backblaze B2      │          ┌───────────▼────────┐          │
│    │  (cold secondary)  │          │   Grafana           │          │
│    └────────────────────┘          └────────────────────┘          │
└──────────────────────────────────────────────────────────────────────┘
```

---

## Componentes

### PostgreSQL 16 + PostGIS 3.4

**Por que PostgreSQL 16?**
- Melhorias de performance em queries paralelas
- `pg_stat_io` para observabilidade granular de I/O
- `COPY FROM ... WHERE` para cargas seletivas
- LTS até 2028

**Por que PostGIS?**
- Monumentos públicos têm localização geográfica (latitude/longitude)
- Queries de proximidade (`ST_DWithin`), área e interseção
- Integração nativa com Leaflet/MapLibre no frontend

**Por que single-node?**
- MVP com ~10k usuários esperados não justifica HA complexo
- pgBackRest + PITR oferece RPO ≤ 5min sem Patroni
- Plano de evolução em `docs/RUNBOOK.md` → seção HA

### PgBouncer (pool_mode=transaction)

**Por que PgBouncer e não RDS Proxy ou pgpool?**
- Gratuito e amplamente testado em produção
- `pool_mode=transaction` é ideal para Spring Boot + HikariCP:
  a conexão física é liberada ao final de cada transação, não da sessão
- max_client_conn=1000 >> max_connections=200 do Postgres

**Limitação conhecida**: `pool_mode=transaction` não suporta:
- `SET SESSION` persistente entre queries
- `LISTEN/NOTIFY`
- Cursores named entre transações

Para esses casos, usar conexão direta (Spring: `DataSource` separado sem pool ou `pgbouncer_pool_mode=session`).

### pgBackRest

**Por que pgBackRest e não pg_dump?**
- Backup incremental/diferencial em nível de bloco (muito mais rápido para BDs grandes)
- WAL archiving contínuo → PITR com granularidade de 5min
- Verificação de integridade com page-level checksum
- Suporte nativo a S3-compatible (R2, B2, MinIO)
- Criptografia AES-256-CBC transparente

**Por que dois repositórios (R2 + B2)?**
- R2: baixa latência, restore rápido, custo 0 de egress (produção primária)
- B2: cold storage barato, off-site geográfico, conformidade com LGPD art. 48

### postgres_exporter

Expõe métricas no formato Prometheus. Queries customizadas em `queries.yaml` incluem:
- Tamanho de geometrias PostGIS por tabela
- Idade do último backup (`monitoring.backup_status`)
- Top 10 queries mais lentas (via `pg_stat_statements`)
- Bloat por tabela

---

## Databases

| Database       | Dono              | Aplicação         | PostGIS |
|----------------|-------------------|-------------------|---------|
| `api_db`       | `api_owner`       | Spring Boot       | ✓       |
| `authentik_db` | `authentik_owner` | Authentik         | ✗       |
| `glitchtip_db` | `glitchtip_owner` | GlitchTip         | ✗       |
| `metabase_db`  | `metabase_owner`  | Metabase          | ✗       |

**Plausible** tem Postgres próprio (isolamento por volume de dados e configurações específicas).

---

## Fluxo de Conexão

```
Aplicação → PgBouncer:6432/api_db
         → Postgres:5432/api_db (como api_owner)
         → Schema public (tabelas de negócio)
         → Schema audit (trigger automático em dados pessoais)
```

## Volumes Docker

| Volume          | Conteúdo                              | Compartilhado com        |
|-----------------|---------------------------------------|--------------------------|
| `pg-data`       | Data directory do Postgres            | pgbackrest (ro)          |
| `pg-socket`     | Unix socket `/var/run/postgresql`     | pgbackrest, pgbouncer    |
| `pg-wal-spool`  | Spool de WAL archiving assíncrono     | pgbackrest               |
| `pg-logs`       | Logs do pgBackRest                    | —                        |

---

## Decisões Arquiteturais

Veja os ADRs em `docs/`:
- **Por que não usar AWS RDS/Aurora**: single-node em VPS é suficiente para MVP, custos menores, sem lock-in
- **Por que pgBackRest em vez de pgdump**: PITR, incremental, verificação de integridade
- **Por que PgBouncer em mode=transaction**: compatível com HikariCP, libera conexões imediatamente
