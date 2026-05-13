#!/bin/bash
# =============================================================
#  rotate_credentials.sh — Rotação de senhas dos roles
#
#  Uso:
#    bash scripts/rotate_credentials.sh [--role NOME] [--generate-userlist] [--help]
#
#  O que faz:
#    1. Gera nova senha segura (32 chars, alphanum + símbolos)
#    2. Aplica no PostgreSQL via ALTER ROLE
#    3. Regenera o userlist.txt do PgBouncer com os hashes SCRAM
#    4. Faz reload do PgBouncer (sem downtime)
#
#  Restrições:
#    - Nunca escreve a nova senha no Git
#    - Sempre pede confirmação antes de rotacionar em produção
#    - Registra a rotação na tabela audit.audit_log
# =============================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${SCRIPT_DIR}/../.env"
TARGET_ROLE=""
GENERATE_USERLIST=false

usage() {
    echo "Uso: $(basename "$0") [OPTIONS]"
    echo ""
    echo "Rotação de credenciais PostgreSQL e regeneração do userlist PgBouncer."
    echo ""
    echo "Opções:"
    echo "  --role <nome>        Rotaciona apenas o role especificado"
    echo "  --generate-userlist  Apenas regenera o userlist.txt do PgBouncer"
    echo "  --help               Exibe esta ajuda"
    echo ""
    echo "Sem --role: rotaciona TODOS os roles de aplicação."
    exit 0
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --role)             TARGET_ROLE="$2"; shift 2 ;;
        --generate-userlist) GENERATE_USERLIST=true; shift ;;
        --help)             usage ;;
        *) echo "Opção desconhecida: $1"; usage ;;
    esac
done

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"; }

# ─── Carrega .env ─────────────────────────────────────────────
if [ -f "$ENV_FILE" ]; then
    set -a; source "$ENV_FILE"; set +a
else
    log "ERRO: .env não encontrado."
    exit 1
fi

# ─── Gera senha segura ────────────────────────────────────────
generate_password() {
    # 32 chars: letras maiúsculas, minúsculas, dígitos, símbolos seguros
    < /dev/urandom tr -dc 'A-Za-z0-9!@#%^&*()-_=+' | head -c 32
}

# ─── Rotaciona um role ────────────────────────────────────────
rotate_role() {
    local rolename="$1"
    local new_password
    new_password=$(generate_password)

    log "Rotacionando role: ${rolename}"

    # Aplica no Postgres
    docker exec postgres psql -U "$POSTGRES_USER" -d postgres -c \
        "ALTER ROLE ${rolename} PASSWORD '${new_password}';" >/dev/null

    # Registra na auditoria (sem logar a senha)
    docker exec postgres psql -U "$POSTGRES_USER" -d postgres -c "
        INSERT INTO audit.audit_log (schema_name, table_name, operation, record_id, new_data)
        VALUES ('pg_catalog', 'pg_roles', 'UPDATE', '${rolename}',
                '{\"action\": \"password_rotation\", \"role\": \"${rolename}\"}'::jsonb);
    " >/dev/null 2>&1 || true

    # Escreve nova senha no .env (substitui o valor existente)
    local env_key
    env_key=$(echo "${rolename}" | tr '[:lower:]' '[:upper:]')
    # Detecta a variável correta no .env
    local env_var="POSTGRES_${env_key}_PASSWORD"

    if grep -q "^${env_var}=" "$ENV_FILE"; then
        # Substitui no .env (compatível com macOS e Linux)
        sed -i.bak "s|^${env_var}=.*|${env_var}=${new_password}|" "$ENV_FILE" \
            && rm -f "${ENV_FILE}.bak"
        log "  ✓ ${env_var} atualizada no .env"
    else
        log "  AVISO: ${env_var} não encontrada no .env — atualize manualmente."
    fi

    echo "${rolename}:${new_password}"
}

# ─── Gera userlist.txt para PgBouncer ────────────────────────
generate_pgbouncer_userlist() {
    log "Gerando userlist.txt para PgBouncer..."

    local userlist_file="${SCRIPT_DIR}/../docker/pgbouncer/userlist.txt"

    # Obtém os hashes SCRAM-SHA-256 diretamente do Postgres
    # O formato é exatamente o que o pgbouncer espera
    docker exec postgres psql -U "$POSTGRES_USER" -d postgres -t -c "
        SELECT '\"' || usename || '\" \"' || passwd || '\"'
        FROM pg_shadow
        WHERE usename IN (
            '${POSTGRES_API_USER}',
            '${POSTGRES_API_READONLY_USER}',
            '${POSTGRES_AUTHENTIK_USER}',
            '${POSTGRES_GLITCHTIP_USER}',
            '${POSTGRES_METABASE_USER}',
            '${POSTGRES_EXPORTER_USER}',
            '${PGBOUNCER_STATS_USER}',
            '${PGBOUNCER_ADMIN_USER}'
        )
        ORDER BY usename;
    " > "$userlist_file" 2>/dev/null

    # Remove linhas em branco
    sed -i '/^$/d' "$userlist_file"

    log "  ✓ userlist.txt gerado em ${userlist_file}"
    log "  Roles incluídos: $(wc -l < "$userlist_file") entradas"

    # Faz reload do PgBouncer (sem downtime)
    if docker ps --filter "name=pgbouncer" --filter "status=running" -q | grep -q .; then
        log "Recarregando PgBouncer..."
        docker exec pgbouncer pgbouncer -R /etc/pgbouncer/pgbouncer.ini && \
            log "  ✓ PgBouncer recarregado." || \
            log "  AVISO: Reload manual necessário: docker restart pgbouncer"
    fi
}

# ─── Fluxo principal ─────────────────────────────────────────
if $GENERATE_USERLIST; then
    generate_pgbouncer_userlist
    exit 0
fi

echo "╔══════════════════════════════════════════════════════════╗"
echo "║            ROTAÇÃO DE CREDENCIAIS                        ║"
echo "╚══════════════════════════════════════════════════════════╝"
echo ""

if [ -n "$TARGET_ROLE" ]; then
    echo "Role alvo: ${TARGET_ROLE}"
else
    echo "Roles alvo: TODOS os roles de aplicação"
fi

echo ""
read -rp "Confirma a rotação? [s/N]: " CONFIRM
[[ "$CONFIRM" =~ ^[Ss]$ ]] || { echo "Cancelado."; exit 0; }

if [ -n "$TARGET_ROLE" ]; then
    rotate_role "$TARGET_ROLE"
else
    rotate_role "${POSTGRES_API_USER}"
    rotate_role "${POSTGRES_API_READONLY_USER}"
    rotate_role "${POSTGRES_AUTHENTIK_USER}"
    rotate_role "${POSTGRES_GLITCHTIP_USER}"
    rotate_role "${POSTGRES_METABASE_USER}"
    rotate_role "${POSTGRES_EXPORTER_USER}"
fi

generate_pgbouncer_userlist

log ""
log "=== Rotação concluída. ==="
log "IMPORTANTE: Atualize as variáveis de ambiente nos serviços que usam as senhas rotacionadas"
log "  e reinicie-os: docker restart <serviço>"
