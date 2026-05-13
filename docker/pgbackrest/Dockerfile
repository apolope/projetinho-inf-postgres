# =============================================================
#  pgBackRest Scheduler
#  Executa backups agendados via cron e verifica integridade
#  Compartilha volumes com o container postgres
# =============================================================
FROM ubuntu:22.04

LABEL description="pgBackRest backup scheduler para PostgreSQL 16"

ENV DEBIAN_FRONTEND=noninteractive

# pgBackRest 2.x via repositório oficial
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        pgbackrest \
        cron \
        curl \
        ca-certificates \
        gettext-base \
        postgresql-client-16 \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

# Usuário não-root que compartilha GID com o postgres dentro do container postgres
# (UID/GID 999 é o padrão da imagem postgres:alpine)
RUN groupadd -g 999 postgres-grp || true \
    && useradd -u 999 -g 999 -M -s /bin/bash pgbackrest-user || true

# Diretórios de trabalho
RUN mkdir -p \
        /etc/pgbackrest \
        /var/log/pgbackrest \
        /var/spool/pgbackrest \
    && chown -R 999:999 /etc/pgbackrest /var/log/pgbackrest /var/spool/pgbackrest

# Template de configuração
COPY pgbackrest.conf.template /etc/pgbackrest/pgbackrest.conf.template

# Crontab dos backups agendados
COPY crontab /etc/cron.d/pgbackrest
RUN chmod 0644 /etc/cron.d/pgbackrest \
    && crontab /etc/cron.d/pgbackrest

# Script de entrypoint que substitui env vars e inicia o cron
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

ENTRYPOINT ["/entrypoint.sh"]
