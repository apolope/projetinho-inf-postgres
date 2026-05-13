#!/bin/bash
# =============================================================
#  Entrypoint do container pgBackRest Scheduler
#  1. Substitui env vars no pgbackrest.conf
#  2. Inicializa a stanza se for a primeira vez
#  3. Inicia o cron daemon em foreground
# =============================================================
set -euo pipefail

echo "[pgbackrest-entrypoint] Iniciando pgBackRest Scheduler..."

# ─── 1. Gera a configuração a partir do template ─────────────
echo "[pgbackrest-entrypoint] Gerando /etc/pgbackrest/pgbackrest.conf..."
envsubst < /etc/pgbackrest/pgbackrest.conf.template \
          > /etc/pgbackrest/pgbackrest.conf
chmod 640 /etc/pgbackrest/pgbackrest.conf

# Injeta variáveis no crontab para que os jobs possam acessá-las
# (cron não herda variáveis de ambiente do processo pai)
printenv | grep -E '^PGBACKREST_' >> /etc/environment
echo "PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin" >> /etc/environment

# ─── 2. Inicializa a stanza (apenas se necessário) ───────────
STANZA="${PGBACKREST_STANZA:-main}"

echo "[pgbackrest-entrypoint] Verificando stanza '${STANZA}'..."
# stanza-create é idempotente; falha silenciosamente se já existir
if pgbackrest --stanza="${STANZA}" --config=/etc/pgbackrest/pgbackrest.conf stanza-create 2>&1; then
    echo "[pgbackrest-entrypoint] Stanza '${STANZA}' pronta."
else
    echo "[pgbackrest-entrypoint] AVISO: stanza-create retornou erro (pode já existir — OK)."
fi

# ─── 3. Inicia o cron daemon ─────────────────────────────────
echo "[pgbackrest-entrypoint] Iniciando cron daemon..."
# Mantém o cron em foreground para que o container não termine
exec cron -f
