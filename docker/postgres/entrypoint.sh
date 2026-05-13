#!/bin/sh
# =============================================================
#  Entrypoint customizado do PostgreSQL
#  Responsabilidades:
#    1. Gerar certificado TLS self-signed (se não fornecido externamente)
#    2. Substituir variáveis de ambiente no pgbackrest.conf
#    3. Chamar o entrypoint oficial do postgres
# =============================================================
set -e

CERT_DIR="/var/lib/postgresql/certs"
CERT_FILE="${TLS_CERT_FILE:-${CERT_DIR}/server.crt}"
KEY_FILE="${TLS_KEY_FILE:-${CERT_DIR}/server.key}"

# ─── 1. Certificado TLS ───────────────────────────────────────
# Em produção, monte os certs reais via volume e defina TLS_CERT_FILE/TLS_KEY_FILE
# Aqui geramos self-signed como fallback seguro para comunicação interna Docker
if [ ! -f "$CERT_FILE" ] || [ ! -f "$KEY_FILE" ]; then
    echo "[postgres-entrypoint] Gerando certificado TLS self-signed..."
    openssl req -new -x509 -days 3650 -nodes \
        -out "$CERT_FILE" \
        -keyout "$KEY_FILE" \
        -subj "/CN=postgres/O=Monumentos/C=BR" \
        -addext "subjectAltName=DNS:postgres,DNS:localhost,IP:127.0.0.1" \
        2>/dev/null
    chmod 600 "$KEY_FILE"
    chmod 644 "$CERT_FILE"
    chown postgres:postgres "$CERT_FILE" "$KEY_FILE"
    echo "[postgres-entrypoint] Certificado gerado em ${CERT_DIR}"
fi

# Informa ao postgresql.conf onde estão os certs
# (usa -c flags no CMD do Dockerfile, mas podemos sobrescrever aqui via env)
export POSTGRES_EXTRA_ARGS="\
    -c ssl_cert_file=${CERT_FILE} \
    -c ssl_key_file=${KEY_FILE}"

# ─── 2. pgBackRest config ─────────────────────────────────────
if [ -f /etc/pgbackrest/pgbackrest.conf.template ]; then
    echo "[postgres-entrypoint] Gerando /etc/pgbackrest/pgbackrest.conf..."
    envsubst < /etc/pgbackrest/pgbackrest.conf.template \
              > /etc/pgbackrest/pgbackrest.conf
    chmod 640 /etc/pgbackrest/pgbackrest.conf
    chown postgres:postgres /etc/pgbackrest/pgbackrest.conf
fi

# ─── 3. Override de archive_mode para dev local ───────────────
# POSTGRES_ARCHIVE_MODE=off desabilita WAL archiving (quando S3 não está disponível)
ARCHIVE_MODE="${POSTGRES_ARCHIVE_MODE:-on}"
if [ "$ARCHIVE_MODE" = "off" ]; then
    echo "[postgres-entrypoint] archive_mode=off (dev local — WAL archiving desabilitado)"
    set -- "$@" -c archive_mode=off
fi

# ─── 4. Entrypoint oficial ────────────────────────────────────
exec docker-entrypoint.sh "$@"
