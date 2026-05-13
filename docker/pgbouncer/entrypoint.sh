#!/bin/sh
# Substitui variáveis de ambiente no pgbouncer.ini e inicia o serviço
set -e

echo "[pgbouncer-entrypoint] Gerando configuração..."
envsubst < /etc/pgbouncer/pgbouncer.ini.template > /etc/pgbouncer/pgbouncer.ini

# userlist.txt deve ser montado como volume com as hashes SCRAM-SHA-256.
# Veja userlist.txt.template e docs/ONBOARDING.md para como gerar as hashes.
if [ ! -f /etc/pgbouncer/userlist.txt ]; then
    echo "[pgbouncer-entrypoint] ERRO: /etc/pgbouncer/userlist.txt não encontrado!"
    echo "  Monte o arquivo via volume. Veja scripts/rotate_credentials.sh"
    exit 1
fi

exec pgbouncer /etc/pgbouncer/pgbouncer.ini
