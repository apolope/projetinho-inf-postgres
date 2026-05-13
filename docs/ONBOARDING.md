# Onboarding — Como rodar localmente

## Objetivo

Guia passo a passo para um dev novo rodar o stack de banco de dados
em até 10 minutos na máquina local.

## Pré-requisitos

- Docker Engine ≥ 24.0 e Docker Compose v2
- Git
- `bash` (Linux/macOS ou WSL2 no Windows)
- Acesso ao repositório Git deste projeto

---

## Em até 2 minutos: O que este repositório faz

Este repositório provisiona e opera a **camada de banco de dados** da plataforma de Monumentos Públicos:

| Componente       | O que faz                                               |
|------------------|---------------------------------------------------------|
| PostgreSQL 16    | Banco principal + PostGIS para dados geoespaciais       |
| PgBouncer        | Pool de conexões (max 1000 clientes → 25 por banco)     |
| pgBackRest       | Backup incremental com PITR para Cloudflare R2 + B2     |
| postgres_exporter| Métricas Prometheus + dashboard Grafana pré-pronto      |

**Este repositório NÃO faz migrations de schema** — cada aplicação (Spring Boot, Authentik, etc.)
faz as suas próprias via Flyway/Liquibase.

---

## Rodando localmente (10 minutos)

### Passo 1 — Clone e configure

```bash
git clone https://github.com/seu-usuario/postgres-infra.git
cd postgres-infra

# Cria o .env a partir do exemplo
cp .env.example .env
```

Edite o `.env` com senhas de desenvolvimento (não use as mesmas que produção):

```bash
# Edite as variáveis — valores de dev podem ser simples
nano .env
# ou: code .env
```

Para desenvolvimento local, você pode usar senhas simples:
```
POSTGRES_USER=postgres
POSTGRES_PASSWORD=devpassword123
POSTGRES_API_DB=api_db
POSTGRES_API_USER=api_owner
POSTGRES_API_PASSWORD=api_dev_pass
# ... preencha o restante com valores de dev
```

Para as variáveis de pgBackRest em dev local, você pode usar MinIO:
```
PGBACKREST_REPO1_TYPE=s3
PGBACKREST_REPO1_S3_BUCKET=backups
PGBACKREST_REPO1_S3_ENDPOINT=localhost:9000
PGBACKREST_REPO1_S3_KEY=minioadmin
PGBACKREST_REPO1_S3_KEY_SECRET=minioadmin
PGBACKREST_REPO1_S3_REGION=us-east-1
PGBACKREST_REPO1_S3_URI_STYLE=path
```

### Passo 2 — Crie a rede Docker compartilhada

```bash
docker network create postgres-net
```

### Passo 3 — Suba o PostgreSQL

```bash
docker compose --env-file .env -f docker/postgres/docker-compose.yml up -d --build
```

Aguarde o healthcheck passar:
```bash
docker ps  # STATUS: healthy
```

### Passo 4 — Verifique a inicialização

```bash
# Logs da inicialização (deve mostrar as extensões e roles criadas)
docker logs postgres 2>&1 | tail -50

# Verifica as databases criadas
docker exec postgres psql -U postgres -d postgres -c "\l"

# Verifica o PostGIS no api_db
docker exec postgres psql -U postgres -d api_db -c "SELECT PostGIS_Version();"
```

### Passo 5 — Gere o userlist.txt e suba o PgBouncer

```bash
# Gera o userlist.txt com os hashes SCRAM do Postgres
bash scripts/rotate_credentials.sh --generate-userlist

# Sobe o PgBouncer
docker compose --env-file .env -f docker/pgbouncer/docker-compose.yml up -d --build
```

### Passo 6 — (Opcional) Suba o postgres_exporter

```bash
docker compose --env-file .env \
  -f exporters/postgres_exporter/docker-compose.yml \
  up -d
```

Acesse as métricas: http://localhost:9187/metrics

### Passo 7 — Healthcheck

```bash
bash scripts/healthcheck.sh --verbose
```

Todos os checks devem passar. ✓

---

## Conectando ao banco localmente

### Via psql (acesso direto ao Postgres)

```bash
# Como superusuário (admin)
docker exec -it postgres psql -U postgres -d api_db

# Como role da aplicação
docker exec -it postgres psql -U api_owner -d api_db
```

### Via PgBouncer (como a aplicação faria)

```bash
# Instale psql na sua máquina ou use o do container
psql -h localhost -p 6432 -U api_owner -d api_db
```

### Via IDE (DBeaver, DataGrip, etc.)

Configure uma nova conexão com:
- **Host**: localhost
- **Porta**: 6432 (PgBouncer) ou 5432 (Postgres direto, via docker exec)
- **Banco**: `api_db`
- **Usuário**: `api_owner`
- **Senha**: valor de `POSTGRES_API_PASSWORD` no seu `.env`

> **Dica**: Para DBeaver com PgBouncer em `pool_mode=transaction`, desabilite
> "Keep alive queries" e "Transaction mode" nas configurações de conexão.

---

## Configurando a aplicação Spring Boot

No `application.yml` ou variáveis de ambiente:

```yaml
spring:
  datasource:
    url: jdbc:postgresql://localhost:6432/api_db
    username: ${POSTGRES_API_USER:api_owner}
    password: ${POSTGRES_API_PASSWORD}
    hikari:
      maximum-pool-size: 20
      minimum-idle: 5
      connection-timeout: 30000
      idle-timeout: 300000
      # Essencial para PgBouncer pool_mode=transaction
      auto-commit: false
```

> **pool_mode=transaction + HikariCP**: certifique-se de que `auto-commit=false`
> e que o Spring não mantém conexões abertas entre requests (o padrão com `@Transactional` está correto).

---

## Parando o ambiente local

```bash
docker compose -f docker/postgres/docker-compose.yml down
docker compose -f docker/pgbouncer/docker-compose.yml down
docker compose -f exporters/postgres_exporter/docker-compose.yml down

# Para remover os volumes também (CUIDADO: apaga todos os dados)
docker compose -f docker/postgres/docker-compose.yml down -v
```

---

## Referências

- `docs/ARCHITECTURE.md` — Visão geral do sistema
- `docs/RUNBOOK.md` — Operação em produção
- `docs/SECURITY.md` — Configurações de segurança
- `scripts/healthcheck.sh` — Verificação de saúde do stack
