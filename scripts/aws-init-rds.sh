#!/usr/bin/env bash
# ==============================================================================
# Inicializa o RDS PostgreSQL 16 (schemas, tabelas, roles e senhas do Secrets Manager)
# Seguro para rodar multiplas vezes (idempotente).
#
# Uso (executado na EC2 app1):
#   /opt/portal-b2b/scripts/aws-init-rds.sh
# ==============================================================================

set -euo pipefail

APP_DIR="/opt/portal-b2b"
ENV_FILE="${APP_DIR}/.env"
INIT_SQL="${APP_DIR}/database/01-init.sql"

if [[ ! -f "${ENV_FILE}" ]]; then
  echo "ERRO: ${ENV_FILE} nao encontrado. Execute aws-sync-env.sh primeiro." >&2
  exit 1
fi

get_env() {
  grep -E "^${1}=" "${ENV_FILE}" | head -n1 | cut -d'=' -f2-
}

RDS_HOST=$(get_env "RDS_HOST")
DB_PORT=$(get_env "DB_PORT")
DB_NAME=$(get_env "DB_NAME")
DB_ADMIN_USER=$(get_env "DB_ADMIN_USER")
DB_ADMIN_PASSWORD=$(get_env "DB_ADMIN_PASSWORD")
AWS_REGION=$(get_env "AWS_REGION")
ENVIRONMENT=$(get_env "ENVIRONMENT")

export PGPASSWORD="${DB_ADMIN_PASSWORD}"
export PGSSLMODE="require"

PSQL="psql -v ON_ERROR_STOP=1 -h ${RDS_HOST} -p ${DB_PORT:-5432} -U ${DB_ADMIN_USER} -d ${DB_NAME:-portal_b2b}"

echo "==> [1/4] Garantindo role portal_ddl e permissao de membro para ${DB_ADMIN_USER} no RDS..."
DDL_PASSWORD=$(aws secretsmanager get-secret-value \
  --region "${AWS_REGION}" \
  --secret-id "portal-b2b/${ENVIRONMENT}/database" \
  --query SecretString --output text | jq -r '.ddl_password')

${PSQL} <<SQL
DO \$\$
BEGIN
  IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = 'portal_ddl') THEN
    CREATE ROLE portal_ddl WITH LOGIN PASSWORD '${DDL_PASSWORD}';
  END IF;
END \$\$;
GRANT portal_ddl TO ${DB_ADMIN_USER};
SQL

echo "==> [2/4] Executando ${INIT_SQL} no RDS (${RDS_HOST})..."
${PSQL} -f "${INIT_SQL}"

echo "==> [3/4] Sincronizando senhas de portal_ddl e das 9 roles svc_* com o Secrets Manager..."
${PSQL} <<SQL
ALTER ROLE portal_ddl WITH PASSWORD '${DDL_PASSWORD}';
ALTER ROLE svc_usuarios WITH PASSWORD '$(get_env DB_PASS_SVC_USUARIOS)';
ALTER ROLE svc_produtos WITH PASSWORD '$(get_env DB_PASS_SVC_PRODUTOS)';
ALTER ROLE svc_fornecimentos WITH PASSWORD '$(get_env DB_PASS_SVC_FORNECIMENTOS)';
ALTER ROLE svc_demanda WITH PASSWORD '$(get_env DB_PASS_SVC_DEMANDA)';
ALTER ROLE svc_mercado WITH PASSWORD '$(get_env DB_PASS_SVC_MERCADO)';
ALTER ROLE svc_negociacao WITH PASSWORD '$(get_env DB_PASS_SVC_NEGOCIACAO)';
ALTER ROLE svc_pedidos WITH PASSWORD '$(get_env DB_PASS_SVC_PEDIDOS)';
ALTER ROLE svc_logistica WITH PASSWORD '$(get_env DB_PASS_SVC_LOGISTICA)';
ALTER ROLE svc_transportadoras WITH PASSWORD '$(get_env DB_PASS_SVC_TRANSPORTADORAS)';
SQL

echo "==> [4/4] Validando login TLS de svc_produtos no RDS..."
PGPASSWORD="$(get_env DB_PASS_SVC_PRODUTOS)" PGSSLMODE="require" \
  psql -h "${RDS_HOST}" -p "${DB_PORT:-5432}" -U svc_produtos -d "${DB_NAME:-portal_b2b}" \
  -c "SELECT current_user, current_database(), inet_server_addr();"

echo "==> RDS inicializado e sincronizado com sucesso!"
