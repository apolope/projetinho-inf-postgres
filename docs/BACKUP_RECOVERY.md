# Backup e Recovery

## Objetivo

Descrever a estratégia de backup, os procedimentos de restore e as metas de RTO/RPO
para a camada Postgres da plataforma de Monumentos Públicos.

## Pré-requisitos

- Container `postgres` e `pgbackrest` em execução
- `.env` configurado com credenciais R2/B2 válidas
- `bash scripts/healthcheck.sh` passando

---

## Estratégia de Backup

### Tipos e Frequência

| Tipo         | Frequência                    | Horário (BRT) | Retenção |
|--------------|-------------------------------|---------------|----------|
| Full         | Semanal (domingo)             | 02:00         | 12 cópias (~3 meses) |
| Differential | Diário (seg–sáb)              | 02:00         | 4 cópias (~1 mês)    |
| Incremental  | 3x ao dia (todos os dias)     | 08h/14h/20h   | 7 cópias (~7 dias)   |
| WAL Archive  | Contínuo (a cada segmento)    | —             | Retido com o backup pai |

**RPO efetivo**: ≤ 5 minutos (intervalo típico de geração de segmentos WAL em produção)
**RTO estimado**: ~30 min para 100GB, ~10 min para 20GB (delta restore + recovery)

### Repositórios

| Repo   | Provedor        | Tipo   | Uso                          |
|--------|-----------------|--------|------------------------------|
| repo1  | Cloudflare R2   | Quente | Restore rápido, backup primário |
| repo2  | Backblaze B2    | Frio   | Off-site geográfico, DR      |

### Segurança dos Backups

- **Criptografia**: AES-256-CBC (chave em `.env`, nunca no repositório Git)
- **Compressão**: zstd nível 6 (redução típica de 60–70% para dados Postgres)
- **Verificação**: page-level checksum, executado automaticamente às quartas 03h
- **Bundle + Block incremental**: agrupa arquivos pequenos e replica apenas páginas alteradas

---

## Verificação de Integridade

A verificação roda automaticamente via cron, mas pode ser executada manualmente:

```bash
# Verifica o backup mais recente (rápido)
bash scripts/verify_backups.sh

# Verifica TODOS os backups no bucket (mais lento)
bash scripts/verify_backups.sh --all
```

O resultado é registrado em `monitoring.backup_status` e exposto via postgres_exporter.
O alerta `BackupVerificationFailed` dispara se a verificação falhar.

---

## Procedimentos de Restore

### 1. Restore do Backup Mais Recente (Padrão)

```bash
# Lista backups disponíveis
bash scripts/restore.sh --list

# Restaura o backup mais recente (pede confirmação)
bash scripts/restore.sh
```

### 2. Restore de um Backup Específico (Point-in-Backup)

```bash
# Lista backups e obtém o label
bash scripts/restore.sh --list

# Restaura um backup específico
bash scripts/restore.sh --set 20260512-020000F
```

### 3. Point-in-Time Recovery (PITR)

```bash
# Restaura até um momento específico no tempo
# Formato: YYYY-MM-DD HH:MM:SS+TZ
bash scripts/restore.sh --target "2026-05-12 14:30:00+00"
```

**Quando usar PITR**: falha humana (DROP TABLE, UPDATE sem WHERE), corrupção lógica.
**Quando não usar PITR**: corrupção física do volume (use restore do backup anterior ao evento).

### 4. Restore Manual (sem script)

```bash
# 1. Para o Postgres
docker stop postgres

# 2. Executa o restore no volume
docker run --rm \
  --volumes-from postgres \
  --env-file .env \
  monumentos/postgres:16-postgis \
  pgbackrest \
    --stanza=main \
    --config=/etc/pgbackrest/pgbackrest.conf \
    --delta \
    --target="2026-05-12 14:30:00+00" \
    --target-action=promote \
    restore

# 3. Inicia o Postgres
docker start postgres

# 4. Verifica
bash scripts/healthcheck.sh --verbose
```

---

## Teste de Restore (Prática Recomendada)

Execute um teste de restore mensal para validar que os backups são recuperáveis:

```bash
# Cria um container temporário com volume separado para o teste
docker run --rm \
  --name postgres-restore-test \
  -e POSTGRES_PASSWORD=test \
  --volumes-from postgres \
  monumentos/postgres:16-postgis \
  pgbackrest \
    --stanza=main \
    --config=/etc/pgbackrest/pgbackrest.conf \
    --db-path=/tmp/restore-test \
    --set=latest \
    restore

# Verifica se o banco subiu corretamente
docker exec postgres-restore-test pg_isready
```

---

## Troubleshooting

### "stanza not found" no primeiro deploy

```bash
# Inicializa a stanza manualmente
docker exec postgres pgbackrest \
  --stanza=main \
  --config=/etc/pgbackrest/pgbackrest.conf \
  stanza-create
```

### "archive_command failed"

Verificar se o pgbackrest está instalado no container postgres:
```bash
docker exec postgres which pgbackrest
docker exec postgres pgbackrest version
```

### Restore muito lento

Use `--delta` (padrão no script): restaura apenas páginas modificadas.
Sem `--delta`: copia todos os arquivos, mesmo os não alterados.

### Erro de credenciais S3

```bash
# Testa a conectividade com o bucket
docker exec postgres pgbackrest \
  --stanza=main \
  --config=/etc/pgbackrest/pgbackrest.conf \
  info
```

---

## Referências

- [pgBackRest User Guide](https://pgbackrest.org/user-guide.html)
- [PITR no pgBackRest](https://pgbackrest.org/user-guide.html#pitr)
- `docs/RUNBOOK.md` — Troubleshooting operacional
