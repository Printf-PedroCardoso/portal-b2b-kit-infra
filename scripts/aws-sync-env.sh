#!/usr/bin/env bash
# ==============================================================================
# Sincroniza segredos do AWS Secrets Manager para:
#   - /opt/portal-b2b/.env       (variáveis dos containers de aplicação — SEM portal_admin, RFI-09.1)
#   - /opt/portal-b2b/.env.admin (credenciais administrativas DB_ADMIN_* e ferramentas admin)
# Executado nas EC2 app1 e app2 (usa a IAM Role da própria instância).
#
# Uso:
#   ./scripts/aws-sync-env.sh <RDS_HOST> <MSG_PRIVATE_IP> <ECR_REGISTRY> [AWS_REGION] [ENVIRONMENT] [NODE_NAME]
# ==============================================================================

set -euo pipefail

RDS_HOST="${1:?Informe o RDS_HOST (sem :5432)}"
MSG_PRIVATE_IP="${2:?Informe o IP privado da EC2 de mensageria (rp-2)}"
ECR_REGISTRY="${3:?Informe o ECR_REGISTRY (ex: 123456789012.dkr.ecr.us-east-2.amazonaws.com)}"
AWS_REGION="${4:-us-east-2}"
ENVIRONMENT="${5:-integracao}"
NODE_NAME="${6:-}"
PROJECT_NAME="portal-b2b"
APP_DIR="/opt/portal-b2b"

# Remove porta caso o output do RDS venha no formato host:5432
RDS_HOST="${RDS_HOST%%:*}"

# Detecta NODE_NAME automaticamente pela tag EC2 se não for informado
if [[ -z "${NODE_NAME}" ]]; then
  TOKEN=$(curl -sS -X PUT "http://169.254.169.254/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 60" 2>/dev/null || true)
  if [[ -n "${TOKEN}" ]]; then
    INSTANCE_ID=$(curl -sS -H "X-aws-ec2-metadata-token: ${TOKEN}" "http://169.254.169.254/latest/meta-data/instance-id" 2>/dev/null || true)
    if [[ -n "${INSTANCE_ID}" ]]; then
      NODE_NAME=$(aws ec2 describe-tags --region "${AWS_REGION}" \
        --filters "Name=resource-id,Values=${INSTANCE_ID}" "Name=key,Values=Node" \
        --query "Tags[0].Value" --output text 2>/dev/null || true)
    fi
  fi
  [[ -z "${NODE_NAME}" || "${NODE_NAME}" == "None" ]] && NODE_NAME="app1"
fi

echo "==> Buscando segredos no AWS Secrets Manager (${PROJECT_NAME}/${ENVIRONMENT}/*)..."

DB_JSON=$(aws secretsmanager get-secret-value \
  --region "${AWS_REGION}" \
  --secret-id "${PROJECT_NAME}/${ENVIRONMENT}/database" \
  --query SecretString --output text)

JWT_JSON=$(aws secretsmanager get-secret-value \
  --region "${AWS_REGION}" \
  --secret-id "${PROJECT_NAME}/${ENVIRONMENT}/auth-jwt" \
  --query SecretString --output text)

REDIS_JSON=$(aws secretsmanager get-secret-value \
  --region "${AWS_REGION}" \
  --secret-id "${PROJECT_NAME}/${ENVIRONMENT}/redis" \
  --query SecretString --output text)

RP_JSON=$(aws secretsmanager get-secret-value \
  --region "${AWS_REGION}" \
  --secret-id "${PROJECT_NAME}/${ENVIRONMENT}/redpanda" \
  --query SecretString --output text 2>/dev/null || echo '{}')

ENV_FILE="${APP_DIR}/.env"
ADMIN_ENV_FILE="${APP_DIR}/.env.admin"
TAGS_FILE="${APP_DIR}/.env.tags"
mkdir -p "${APP_DIR}/certs/redpanda"

# Em producao/hml, health check estrito ativo por padrao; em integracao pode ser sobrescrito
HEALTH_STRICT_DEFAULT="true"
if [[ "${ENVIRONMENT}" == "integracao" ]]; then
  HEALTH_STRICT_DEFAULT="false"
fi

# .env de runtime dos serviços (RFI-09.1: NÃO inclui DB_ADMIN_USER / DB_ADMIN_PASSWORD)
cat > "${ENV_FILE}" <<EOF
# Gerado automaticamente por aws-sync-env.sh em $(date -u +"%Y-%m-%dT%H:%M:%SZ")
AWS_REGION=${AWS_REGION}
ENVIRONMENT=${ENVIRONMENT}
NODE_NAME=${NODE_NAME}
APP_VERSION=1.0.0
ECR_REGISTRY=${ECR_REGISTRY}
HEALTH_STRICT_MODE=${HEALTH_STRICT_DEFAULT}

RDS_HOST=${RDS_HOST}
DB_PORT=5432
DB_NAME=portal_b2b
MSG_PRIVATE_IP=${MSG_PRIVATE_IP}
KAFKA_BOOTSTRAP_SERVERS=${MSG_PRIVATE_IP}:19092
SCHEMA_REGISTRY_URL=http://${MSG_PRIVATE_IP}:18081
KAFKA_SECURITY_PROTOCOL=PLAINTEXT
REDPANDA_SUPERUSER=$(echo "${RP_JSON}" | jq -r '.super_user // "admin"')
REDPANDA_SUPERUSER_PASSWORD=$(echo "${RP_JSON}" | jq -r '.super_password // ""')

REDIS_PORT=$(echo "${REDIS_JSON}" | jq -r '.port')
REDIS_PASSWORD=$(echo "${REDIS_JSON}" | jq -r '.password')

JWT_SECRET_KEY=$(echo "${JWT_JSON}" | jq -r '.jwt_secret_key')
JWT_ALGORITHM=$(echo "${JWT_JSON}" | jq -r '.algorithm')
ACCESS_TOKEN_EXPIRE_MINUTES=$(echo "${JWT_JSON}" | jq -r '.access_token_expire_minutes')

DB_PASS_SVC_USUARIOS=$(echo "${DB_JSON}" | jq -r '.roles.svc_usuarios')
DB_PASS_SVC_PRODUTOS=$(echo "${DB_JSON}" | jq -r '.roles.svc_produtos')
DB_PASS_SVC_FORNECIMENTOS=$(echo "${DB_JSON}" | jq -r '.roles.svc_fornecimentos')
DB_PASS_SVC_DEMANDA=$(echo "${DB_JSON}" | jq -r '.roles.svc_demanda')
DB_PASS_SVC_MERCADO=$(echo "${DB_JSON}" | jq -r '.roles.svc_mercado')
DB_PASS_SVC_NEGOCIACAO=$(echo "${DB_JSON}" | jq -r '.roles.svc_negociacao')
DB_PASS_SVC_PEDIDOS=$(echo "${DB_JSON}" | jq -r '.roles.svc_pedidos')
DB_PASS_SVC_LOGISTICA=$(echo "${DB_JSON}" | jq -r '.roles.svc_logistica')
DB_PASS_SVC_TRANSPORTADORAS=$(echo "${DB_JSON}" | jq -r '.roles.svc_transportadoras')
EOF

# .env.admin segregado para scripts administrativos e docker-compose.admin.aws.yml (RFI-09.1)
# Prioriza .username/.password pois a Lambda de rotacao automatica RDS (RNF-25) atualiza .password.
cat > "${ADMIN_ENV_FILE}" <<EOF
# Credenciais administrativas segregadas (RFI-09.1) — NAO usado pelos containers de aplicacao
DB_ADMIN_USER=$(echo "${DB_JSON}" | jq -r '.username // .admin_user')
DB_ADMIN_PASSWORD=$(echo "${DB_JSON}" | jq -r '.password // .admin_password')
DB_DDL_USER=$(echo "${DB_JSON}" | jq -r '.ddl_user // "portal_ddl"')
DB_DDL_PASSWORD=$(echo "${DB_JSON}" | jq -r '.ddl_password // ""')
PGADMIN_DEFAULT_EMAIL=admin@portalb2b.local
PGADMIN_DEFAULT_PASSWORD=$(echo "${DB_JSON}" | jq -r '.password // .admin_password')
KAFKA_UI_USER=$(echo "${RP_JSON}" | jq -r '.super_user // "admin"')
KAFKA_UI_PASSWORD=$(echo "${RP_JSON}" | jq -r '.super_password // ""')
KAFKA_TRUSTSTORE_PASSWORD=$(echo "${RP_JSON}" | jq -r '.super_password // ""')
EOF

chmod 600 "${ENV_FILE}" "${ADMIN_ENV_FILE}"
touch "${TAGS_FILE}"
chmod 600 "${TAGS_FILE}"

echo "==> Arquivos ${ENV_FILE} e ${ADMIN_ENV_FILE} gerados com sucesso (permissão 600, nó=${NODE_NAME})."
