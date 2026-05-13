# =============================================================
#  PostgreSQL 16 + PostGIS 3.4 + pgBackRest
#
#  Base: postgis/postgis:16-3.4 (Debian Bookworm)
#
#  Por que não postgres:16-alpine + apk add postgis?
#  O apk instala o PostGIS compilado contra o PostgreSQL do Alpine
#  (/usr/lib/postgresql/), mas a imagem oficial do Postgres usa
#  /usr/local/lib/postgresql/ — paths incompatíveis, extensão
#  não carrega. postgis/postgis:16-3.4 resolve isso compilando
#  o PostGIS contra o binário oficial do Postgres.
# =============================================================
FROM postgis/postgis:16-3.4

LABEL maintainer="infra@seudominio.com.br" \
      description="PostgreSQL 16 com PostGIS 3.4, pgBackRest e hardening para produção" \
      version="0.1.0"

# ─── Pacotes adicionais via apt ───────────────────────────────
# pgbackrest: backup com WAL archiving
# gettext-base: fornece envsubst para substituição de vars em templates
# openssl: geração de certificado TLS self-signed no startup
# locales: necessário para gerar pt_BR.UTF-8 (Debian não vem com ele)
# (PostGIS já vem na imagem base)
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        pgbackrest \
        gettext-base \
        openssl \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

# ─── Configs PostgreSQL ───────────────────────────────────────
# Paths relativos à raiz do repositório (build context = repo root)
COPY docker/postgres/conf/postgresql.conf /etc/postgresql/postgresql.conf
COPY docker/postgres/conf/pg_hba.conf     /etc/postgresql/pg_hba.conf
COPY docker/postgres/conf/pg_ident.conf   /etc/postgresql/pg_ident.conf

# ─── Config pgBackRest (template — env vars substituídas no startup) ─
COPY docker/postgres/pgbackrest.conf.template /etc/pgbackrest/pgbackrest.conf.template
RUN mkdir -p /etc/pgbackrest /var/log/pgbackrest /var/spool/pgbackrest \
    && chown -R postgres:postgres /etc/pgbackrest /var/log/pgbackrest /var/spool/pgbackrest

# ─── Scripts de inicialização do banco ───────────────────────
# Executados em ordem alfanumérica pelo entrypoint oficial do postgres
# APENAS na primeira vez que o volume de dados está vazio
COPY init/ /docker-entrypoint-initdb.d/
# chmod only our scripts — the base image's 10_postgis.sh uses ${psql[@]} from
# the parent shell and must be sourced (non-executable). Making it executable
# causes it to run as a subprocess without ${psql[@]}, failing and stopping init.
RUN chmod +x /docker-entrypoint-initdb.d/10_roles.sh \
             /docker-entrypoint-initdb.d/20_databases.sh

# ─── Entrypoint customizado ───────────────────────────────────
# Prepara certs TLS e config pgBackRest antes de chamar o entrypoint oficial
COPY docker/postgres/entrypoint.sh /usr/local/bin/postgres-custom-entrypoint.sh
RUN chmod +x /usr/local/bin/postgres-custom-entrypoint.sh

# Diretório para certs TLS gerados em runtime
RUN mkdir -p /var/lib/postgresql/certs \
    && chown postgres:postgres /var/lib/postgresql/certs

EXPOSE 5432

ENTRYPOINT ["/usr/local/bin/postgres-custom-entrypoint.sh"]
CMD ["postgres", \
     "-c", "config_file=/etc/postgresql/postgresql.conf", \
     "-c", "hba_file=/etc/postgresql/pg_hba.conf", \
     "-c", "ident_file=/etc/postgresql/pg_ident.conf"]
