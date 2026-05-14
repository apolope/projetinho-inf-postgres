# =============================================================
#  PgBouncer — Connection Pooler
#  Base: alpine (menor footprint possível)
# =============================================================
FROM alpine:3.19

LABEL description="PgBouncer connection pooler para PostgreSQL 16"

# pgbouncer está no repositório Alpine Community
RUN apk add --no-cache \
        pgbouncer \
        gettext \
        openssl \
        netcat-openbsd \
    && rm -rf /var/cache/apk/*

# Template da configuração — env vars substituídas no entrypoint
COPY pgbouncer.ini.template /etc/pgbouncer/pgbouncer.ini.template

# userlist.txt é montado como secret/volume (não vai no Git)
# O template é apenas para documentação do formato esperado
COPY userlist.txt.template /etc/pgbouncer/userlist.txt.template

COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

# Cria usuário não-root para rodar o pgbouncer
RUN addgroup -S pgbouncer && adduser -S -G pgbouncer pgbouncer \
    && mkdir -p /var/log/pgbouncer /var/run/pgbouncer \
    && chown -R pgbouncer:pgbouncer /var/log/pgbouncer /var/run/pgbouncer /etc/pgbouncer

EXPOSE 6432

USER pgbouncer

ENTRYPOINT ["/entrypoint.sh"]
