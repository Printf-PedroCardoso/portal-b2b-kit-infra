#!/usr/bin/env bash
# ==============================================================================
# Inicializa o RDS PostgreSQL 17:
#   1. Garante roles (portal_ddl e as 9 roles svc_*) e sincroniza senhas com o
#      AWS Secrets Manager / /opt/portal-b2b/.env.
#   2. Executa aws-migrate-rds.sh para aplicar o SQL oficial do repositorio
#      zzMaverick/BDSD (baseline + migrations/*.sql + permissoes das roles).
#   3. Valida conexao TLS de svc_produtos e a carga dos perfis iniciais.
#
# Seguro para rodar multiplas vezes (idempotente).
#
# Uso (executado na EC2 app1):
#   /opt/portal-b2b/scripts/aws-init-rds.sh
#   /opt/portal-b2b/scripts/aws-init-rds.sh --reset-database --confirm-destroy
#   /opt/portal-b2b/scripts/aws-init-rds.sh --ref <sha|branch>
# ==============================================================================

set -euo pipefail

APP_DIR="/opt/portal-b2b"
ENV_FILE="${APP_DIR}/.env"
ADMIN_ENV_FILE="${APP_DIR}/.env.admin"
MIGRATE_SCRIPT="${APP_DIR}/scripts/aws-migrate-rds.sh"

if [[ ! -f "${ENV_FILE}" ]]; then
  echo "ERRO: ${ENV_FILE} nao encontrado. Execute aws-sync-env.sh primeiro." >&2
  exit 1
fi

get_env() {
  local val=""
  if [[ -f "${ADMIN_ENV_FILE}" ]]; then
    val=$(grep -E "^${1}=" "${ADMIN_ENV_FILE}" | head -n1 | cut -d'=' -f2- || true)
  fi
  if [[ -z "${val}" ]]; then
    val=$(grep -E "^${1}=" "${ENV_FILE}" | head -n1 | cut -d'=' -f2- || true)
  fi
  printf '%s' "${val}"
}

RDS_HOST=$(get_env "RDS_HOST")
DB_PORT=$(get_env "DB_PORT")
DB_NAME=$(get_env "DB_NAME")
DB_ADMIN_USER=$(get_env "DB_ADMIN_USER")
DB_ADMIN_PASSWORD=$(get_env "DB_ADMIN_PASSWORD")
AWS_REGION=$(get_env "AWS_REGION")
ENVIRONMENT=$(get_env "ENVIRONMENT")

DB_PORT="${DB_PORT:-5432}"
DB_NAME="${DB_NAME:-portal_b2b}"

export PGPASSWORD="${DB_ADMIN_PASSWORD}"
export PGSSLMODE="require"

PSQL_ADMIN="psql -X -v ON_ERROR_STOP=1 -h ${RDS_HOST} -p ${DB_PORT} -U ${DB_ADMIN_USER} -d postgres"

echo "==> [1/3] Garantindo roles (portal_ddl e 9 svc_*) e sincronizando senhas com o Secrets Manager..."
DDL_PASSWORD=$(aws secretsmanager get-secret-value \
  --region "${AWS_REGION}" \
  --secret-id "portal-b2b/${ENVIRONMENT}/database" \
  --query SecretString --output text | jq -r '.ddl_password')

ensure_role() {
  local role_name="$1"
  local role_pass="$2"
  local pass_esc
  pass_esc=$(printf '%s' "${role_pass}" | sed "s/'/''/g")

  ${PSQL_ADMIN} <<SQL
DO \$\$
BEGIN
  IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = '${role_name}') THEN
    CREATE ROLE ${role_name} LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION PASSWORD '${pass_esc}';
  ELSE
    ALTER ROLE ${role_name} WITH LOGIN PASSWORD '${pass_esc}';
  END IF;
END \$\$;
SQL
}

ensure_role "portal_ddl" "${DDL_PASSWORD}"
${PSQL_ADMIN} -c "GRANT portal_ddl TO ${DB_ADMIN_USER};"

ensure_role "svc_usuarios"        "$(get_env DB_PASS_SVC_USUARIOS)"
ensure_role "svc_produtos"        "$(get_env DB_PASS_SVC_PRODUTOS)"
ensure_role "svc_fornecimentos"   "$(get_env DB_PASS_SVC_FORNECIMENTOS)"
ensure_role "svc_demanda"         "$(get_env DB_PASS_SVC_DEMANDA)"
ensure_role "svc_mercado"         "$(get_env DB_PASS_SVC_MERCADO)"
ensure_role "svc_negociacao"      "$(get_env DB_PASS_SVC_NEGOCIACAO)"
ensure_role "svc_pedidos"         "$(get_env DB_PASS_SVC_PEDIDOS)"
ensure_role "svc_logistica"       "$(get_env DB_PASS_SVC_LOGISTICA)"
ensure_role "svc_transportadoras" "$(get_env DB_PASS_SVC_TRANSPORTADORAS)"

echo "==> [2/3] Aplicando schema e migrations do repositorio zzMaverick/BDSD..."
"${MIGRATE_SCRIPT}" "$@"

echo "==> [3/3] Validando login TLS de svc_produtos e estrutura do banco no RDS..."
PGPASSWORD="$(get_env DB_PASS_SVC_PRODUTOS)" PGSSLMODE="require" \
  psql -X -v ON_ERROR_STOP=1 -h "${RDS_HOST}" -p "${DB_PORT}" -U svc_produtos -d "${DB_NAME}" \
  -c "SELECT current_user, current_database(), version();" \
  -c "SELECT nome, ativo FROM public.perfil ORDER BY nome;"

echo "==> RDS inicializado, migrado e validado com sucesso!"
