# Runbook — Operação Dia-a-Dia

## Objetivo

Guia operacional para manutenção, troubleshooting e resposta a incidentes
da camada Postgres da plataforma de Monumentos Públicos.

## Pré-requisitos

- Acesso SSH à VPS
- `docker` no PATH com permissão de execução
- `.env` configurado na raiz do repositório

---

## Comandos cotidianos

```bash
# Status dos containers
docker ps --filter "name=postgres" --filter "name=pgbouncer" --filter "name=pgbackrest"

# Logs do Postgres (últimas 100 linhas)
docker logs postgres --tail 100 -f

# Logs do pgBackRest
docker logs pgbackrest --tail 50 -f

# Conectar como superusuário
docker exec -it postgres psql -U postgres

# Ver conexões ativas
docker exec postgres psql -U postgres -c \
  "SELECT pid, usename, datname, state, query_start, left(query,80) FROM pg_stat_activity ORDER BY query_start;"

# Ver pools do PgBouncer
docker exec pgbouncer psql -h 127.0.0.1 -p 6432 -U pgbouncer_stats pgbouncer -c "SHOW POOLS;"
```

---

## Checklist de Deploy em Produção

Antes de cada deploy:
- [ ] `git pull` na VPS
- [ ] `bash scripts/backup_now.sh --type full` (backup antes de qualquer mudança)
- [ ] `docker compose ... build` para reconstruir imagens
- [ ] `docker compose ... up -d` para subir com zero-downtime (rolling restart não disponível em single-node)
- [ ] `bash scripts/healthcheck.sh --verbose`
- [ ] Monitorar alertas Grafana por 10 minutos após deploy

---

## Troubleshooting

### Postgres não sobe

```bash
docker logs postgres --tail 100

# Causas comuns:
# 1. Volume com permissão errada
docker exec postgres ls -la /var/lib/postgresql/data

# 2. Configuração inválida no postgresql.conf
docker exec postgres postgres -t -c config_file=/etc/postgresql/postgresql.conf

# 3. Porta 5432 em uso por outro processo no host
lsof -i :5432
```

### PgBouncer retorna "no more connections"

```bash
# Ver uso do pool
docker exec pgbouncer psql -h 127.0.0.1 -p 6432 -U pgbouncer_stats pgbouncer \
  -c "SHOW POOLS;"

# Identificar queries longas bloqueando conexões
docker exec postgres psql -U postgres -c \
  "SELECT pid, usename, state, wait_event_type, wait_event,
          EXTRACT(EPOCH FROM NOW() - state_change) AS duration_s,
          left(query, 100) AS query
   FROM pg_stat_activity
   WHERE state != 'idle'
   ORDER BY duration_s DESC NULLS LAST
   LIMIT 20;"

# Matar uma query específica (substituir PID)
docker exec postgres psql -U postgres -c "SELECT pg_cancel_backend(<pid>);"
# Se não cancelar: pg_terminate_backend (SIGKILL)
docker exec postgres psql -U postgres -c "SELECT pg_terminate_backend(<pid>);"
```

### Queries lentas

```bash
# Top 10 queries mais lentas (média)
docker exec postgres psql -U postgres -d api_db -c "
SELECT
  LEFT(query, 120) AS query_snippet,
  calls,
  ROUND(mean_exec_time::numeric, 2) AS mean_ms,
  ROUND(total_exec_time::numeric, 0) AS total_ms,
  rows / calls AS avg_rows
FROM pg_stat_statements
ORDER BY mean_exec_time DESC
LIMIT 10;"

# Reset das estatísticas (após analisar)
docker exec postgres psql -U postgres -c "SELECT pg_stat_statements_reset();"
```

### Disco quase cheio

```bash
# Tamanho dos databases
docker exec postgres psql -U postgres -c \
  "SELECT datname, pg_size_pretty(pg_database_size(datname)) FROM pg_database ORDER BY pg_database_size(datname) DESC;"

# Tabelas maiores no api_db
docker exec postgres psql -U postgres -d api_db -c \
  "SELECT tablename, pg_size_pretty(pg_total_relation_size(tablename::regclass)) AS size
   FROM pg_tables WHERE schemaname='public'
   ORDER BY pg_total_relation_size(tablename::regclass) DESC LIMIT 10;"

# Espaço em disco da VPS
df -h /var/lib/docker

# Limpa WAL arquivados desnecessários (cuidado: só após verificar backup)
docker exec postgres pgbackrest \
  --stanza=main --config=/etc/pgbackrest/pgbackrest.conf expire

# Tablespace usage estimado (excluindo índices)
docker exec postgres psql -U postgres -d api_db -c \
  "SELECT schemaname, tablename,
          pg_size_pretty(pg_table_size(schemaname||'.'||tablename)) AS table_only
   FROM pg_tables WHERE schemaname='public'
   ORDER BY pg_table_size(schemaname||'.'||tablename) DESC LIMIT 10;"
```

### VACUUM e Autovacuum atrasado

```bash
# Tabelas com mais dead tuples
docker exec postgres psql -U postgres -d api_db -c \
  "SELECT schemaname, relname, n_dead_tup, n_live_tup,
          round(100.0 * n_dead_tup / NULLIF(n_live_tup, 0), 2) AS dead_pct,
          last_autovacuum, last_autoanalyze
   FROM pg_stat_user_tables
   ORDER BY n_dead_tup DESC LIMIT 10;"

# VACUUM forçado (sem bloqueio de leitura/escrita)
docker exec postgres psql -U postgres -d api_db -c \
  "VACUUM ANALYZE public.monuments;"

# VACUUM FULL (bloqueante — evite em produção, use apenas em manutenção programada)
# docker exec postgres psql -U postgres -d api_db -c "VACUUM FULL public.monuments;"
```

### Backup falhou

```bash
# Verifica os logs do cron de backup
docker logs pgbackrest --tail 100

# Testa manualmente
bash scripts/backup_now.sh --type incr

# Verifica conectividade com o bucket
docker exec postgres pgbackrest \
  --stanza=main --config=/etc/pgbackrest/pgbackrest.conf info

# Se der erro de stanza, re-inicializa
docker exec postgres pgbackrest \
  --stanza=main --config=/etc/pgbackrest/pgbackrest.conf stanza-create
```

### Locks / Deadlocks

```bash
# Ver locks aguardando
docker exec postgres psql -U postgres -d api_db -c "
SELECT
  blocked_locks.pid          AS blocked_pid,
  blocked_activity.usename   AS blocked_user,
  blocking_locks.pid         AS blocking_pid,
  blocking_activity.usename  AS blocking_user,
  blocked_activity.query     AS blocked_statement,
  blocking_activity.query    AS current_statement_in_blocking_process
FROM pg_catalog.pg_locks blocked_locks
JOIN pg_catalog.pg_stat_activity blocked_activity
  ON blocked_activity.pid = blocked_locks.pid
JOIN pg_catalog.pg_locks blocking_locks
  ON blocking_locks.locktype = blocked_locks.locktype
  AND blocking_locks.relation IS NOT DISTINCT FROM blocked_locks.relation
  AND blocking_locks.pid != blocked_locks.pid
JOIN pg_catalog.pg_stat_activity blocking_activity
  ON blocking_activity.pid = blocking_locks.pid
WHERE NOT blocked_locks.granted;"
```

---

## Manutenção Programada

### Mensal
- [ ] Rodar `bash scripts/verify_backups.sh --all`
- [ ] Revisar slow queries: `pg_stat_statements`
- [ ] Verificar bloat: `pg_table_bloat` no Grafana
- [ ] `REFRESH MATERIALIZED VIEW audit.data_retention_report;`

### Trimestral
- [ ] `bash scripts/rotate_credentials.sh` — rotação de senhas
- [ ] Revisar `pg_hba.conf` — remover acessos obsoletos
- [ ] Testar restore em container efêmero (ver `docs/BACKUP_RECOVERY.md`)
- [ ] Atualizar imagens Docker: `docker pull postgres:16-alpine`

### Anual
- [ ] Avaliar upgrade de versão PostgreSQL (16 → 17 quando disponível)
- [ ] Revisar tuning do `postgresql.conf` (crescimento de dados)
- [ ] Revisar política de retenção LGPD

---

## Escalando o Banco (futuro)

Quando o single-node não for mais suficiente:

1. **Read replicas**: adicionar `postgres-replica` com `wal_level=replica` e `primary_conninfo`
2. **Patroni** para HA automático com failover (substitui single-node por cluster de 3 nós)
3. **Sharding** com Citus para workloads muito grandes
4. **Migração para RDS Aurora**: se o custo de operação superar o da cloud

> Ver `docs/ARCHITECTURE.md` para o plano de evolução.
