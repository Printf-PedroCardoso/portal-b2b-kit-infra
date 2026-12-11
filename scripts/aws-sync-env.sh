#!/usr/bin/env bash
# ==============================================================================
# Sincroniza segredos do AWS Secrets Manager para:
#   - /opt/portal-b2b/.env          (variáveis dos containers de aplicação — SEM portal_admin, RFI-09.1)
#   - /opt/portal-b2b/.env.usuarios (chave RSA PEM multilinha e JWT_KEY_ID exclusivos do usuarios-service, issue #10)
#   - /opt/portal-b2b/.env.admin    (credenciais administrativas DB_ADMIN_* e ferramentas admin)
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

USUARIOS_EMAIL_JSON=$(aws secretsmanager get-secret-value \
  --region "${AWS_REGION}" \
  --secret-id "${PROJECT_NAME}/${ENVIRONMENT}/usuarios-email" \
  --query SecretString --output text 2>/dev/null || echo '{}')

ENV_FILE="${APP_DIR}/.env"
USUARIOS_ENV_FILE="${APP_DIR}/.env.usuarios"
ADMIN_ENV_FILE="${APP_DIR}/.env.admin"
TAGS_FILE="${APP_DIR}/.env.tags"
mkdir -p "${APP_DIR}/certs/redpanda"

# Preserva COMPOSE_PROFILES (ex.: redpanda-cluster na topologia 2+1) se ja estiver definido no .env da instancia
EXISTING_COMPOSE_PROFILES=""
if [[ -f "${ENV_FILE}" ]]; then
  EXISTING_COMPOSE_PROFILES=$(grep -E '^COMPOSE_PROFILES=' "${ENV_FILE}" | head -n1 | cut -d'=' -f2- || true)
fi

# Health check estrito ativo por padrao (verifica RDS + Redpanda + 9 servicos - RNF-05, RFI-03);
# pode ser sobrescrito via variavel de ambiente HEALTH_STRICT_MODE=false em manutencoes pontuais.
HEALTH_STRICT_DEFAULT="${HEALTH_STRICT_MODE:-true}"

# Preserva SASL_SSL e lista de brokers se a CA PEM do Redpanda ja estiver provisionada na EC2
KAFKA_PROTOCOL_DEFAULT="PLAINTEXT"
KAFKA_BROKERS_VALUE="${MSG_PRIVATE_IP}:19092"
if [[ -f "${APP_DIR}/certs/redpanda/ca.crt" ]]; then
  KAFKA_PROTOCOL_DEFAULT="SASL_SSL"
  if [[ -f "${ENV_FILE}" ]]; then
    EXISTING_BROKERS=$(grep -E '^KAFKA_BOOTSTRAP_SERVERS=' "${ENV_FILE}" | head -n1 | cut -d'=' -f2- || true)
    if [[ "${EXISTING_BROKERS}" == *","* ]]; then
      KAFKA_BROKERS_VALUE="${EXISTING_BROKERS}"
    fi
  fi
fi

# Helper para emitir credenciais Kafka por servico apenas quando presentes no Secrets Manager
# (quando vazias, o docker-compose.aws.yml faz fallback automatico para REDPANDA_SUPERUSER)
emit_kafka_svc_env() {
  local svc_key="$1"
  local env_suffix="$2"
  local pass
  pass=$(echo "${RP_JSON}" | jq -r --arg k "${svc_key}" '.users[$k] // ""')
  if [[ -n "${pass}" ]]; then
    printf 'KAFKA_USER_%s=%s\n' "${env_suffix}" "${svc_key}"
    printf 'KAFKA_PASS_%s=%s\n' "${env_suffix}" "${pass}"
  else
    printf 'KAFKA_USER_%s=\n' "${env_suffix}"
    printf 'KAFKA_PASS_%s=\n' "${env_suffix}"
  fi
}

JWKS_URL_VALUE=$(echo "${JWT_JSON}" | jq -r '.jwks_url // "http://usuarios-service:8101/.well-known/jwks.json"')
JWT_KEY_ID_VALUE=$(echo "${JWT_JSON}" | jq -r --arg env "${ENVIRONMENT}" '.key_id // ("portal-b2b-" + $env + "-rsa-1")')
JWT_RSA_PRIVATE_KEY_PEM_VALUE=$(echo "${JWT_JSON}" | jq -r '.rsa_private_key_pem // ""')
FRONTEND_SESSION_SECRET_VALUE=$(echo "${JWT_JSON}" | jq -r '.frontend_session_secret // ""')
if [[ -z "${FRONTEND_SESSION_SECRET_VALUE}" ]]; then
  FRONTEND_SESSION_SECRET_VALUE=$(printf 'frontend-session:%s' "$(echo "${JWT_JSON}" | jq -r '.jwt_secret_key')" | sha256sum | awk '{print $1}')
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
KAFKA_BOOTSTRAP_SERVERS=${KAFKA_BROKERS_VALUE}
KAFKA_BOOTSTRAP=${KAFKA_BROKERS_VALUE}
SCHEMA_REGISTRY_URL=http://${MSG_PRIVATE_IP}:18081
KAFKA_SECURITY_PROTOCOL=${KAFKA_PROTOCOL_DEFAULT}
KAFKA_SASL_MECHANISM=$(echo "${RP_JSON}" | jq -r '.mechanism // "SCRAM-SHA-256"')
KAFKA_SSL_CAFILE=/etc/portal-certs/ca.crt
REDPANDA_SUPERUSER=$(echo "${RP_JSON}" | jq -r '.super_user // "admin"')
REDPANDA_SUPERUSER_PASSWORD=$(echo "${RP_JSON}" | jq -r '.super_password // ""')
$(emit_kafka_svc_env "svc_usuarios" "SVC_USUARIOS")
$(emit_kafka_svc_env "svc_produtos" "SVC_PRODUTOS")
$(emit_kafka_svc_env "svc_fornecimentos" "SVC_FORNECIMENTOS")
$(emit_kafka_svc_env "svc_demanda" "SVC_DEMANDA")
$(emit_kafka_svc_env "svc_mercado" "SVC_MERCADO")
$(emit_kafka_svc_env "svc_negociacao" "SVC_NEGOCIACAO")
$(emit_kafka_svc_env "svc_pedidos" "SVC_PEDIDOS")
$(emit_kafka_svc_env "svc_logistica" "SVC_LOGISTICA")
$(emit_kafka_svc_env "svc_transportadoras" "SVC_TRANSPORTADORAS")

REDIS_PORT=$(echo "${REDIS_JSON}" | jq -r '.port')
REDIS_PASSWORD=$(echo "${REDIS_JSON}" | jq -r '.password')

IDENTITY_BASE_URL=$(echo "${JWT_JSON}" | jq -r '.identity_base_url // "http://usuarios-service:8101"')
JWKS_URL=${JWKS_URL_VALUE}
JWT_JWKS_URL=${JWKS_URL_VALUE}
JWT_ISSUER=$(echo "${JWT_JSON}" | jq -r '.issuer // "identity-service"')
JWT_AUDIENCE=$(echo "${JWT_JSON}" | jq -r '.audience // "b2b-platform"')
JWT_SECRET_KEY=$(echo "${JWT_JSON}" | jq -r '.jwt_secret_key')
JWT_ALGORITHM=$(echo "${JWT_JSON}" | jq -r '.algorithm // "HS256"')
ACCESS_TOKEN_EXPIRE_MINUTES=$(echo "${JWT_JSON}" | jq -r '.access_token_expire_minutes // 15')

FRONTEND_AUTH_MODE=identity
FRONTEND_SESSION_SECRET=${FRONTEND_SESSION_SECRET_VALUE}
PRODUTOS_BASE_URL=http://produtos-service:8102
FORNECIMENTOS_BASE_URL=http://fornecimentos-service:8103
DEMANDA_BASE_URL=http://demanda-service:8104
MERCADO_BASE_URL=http://mercado-service:8105
NEGOCIACAO_BASE_URL=http://negociacao-service:8106
PEDIDOS_BASE_URL=http://pedidos-service:8107
LOGISTICA_BASE_URL=http://logistica-service:8108
TRANSPORTADORAS_BASE_URL=http://transportadoras-service:8109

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

if [[ -n "${EXISTING_COMPOSE_PROFILES}" ]]; then
  printf 'COMPOSE_PROFILES=%s\n' "${EXISTING_COMPOSE_PROFILES}" >> "${ENV_FILE}"
fi

# .env.admin segregado para scripts administrativos e docker-compose.admin.aws.yml (RFI-09.1)
# Prioriza .username/.password pois a Lambda de rotacao automatica RDS (RNF-25) atualiza .password.
cat > "${ADMIN_ENV_FILE}" <<EOF
# Credenciais administrativas segregadas (RFI-09.1) — NAO usado pelos containers de aplicacao
DB_ADMIN_USER=$(echo "${DB_JSON}" | jq -r '.username // .admin_user')
DB_ADMIN_PASSWORD=$(echo "${DB_JSON}" | jq -r '.password // .admin_password')
DB_DDL_USER=$(echo "${DB_JSON}" | jq -r '.ddl_user // "portal_ddl"')
DB_DDL_PASSWORD=$(echo "${DB_JSON}" | jq -r '.ddl_password // ""')
PGADMIN_DEFAULT_EMAIL=admin@portalb2b.com
PGADMIN_DEFAULT_PASSWORD=$(echo "${DB_JSON}" | jq -r '.password // .admin_password')
KAFKA_UI_USER=$(echo "${RP_JSON}" | jq -r '.super_user // "admin"')
KAFKA_UI_PASSWORD=$(echo "${RP_JSON}" | jq -r '.super_password // ""')
KAFKA_TRUSTSTORE_PASSWORD=$(echo "${RP_JSON}" | jq -r '.super_password // ""')
EOF

# .env.usuarios exclusivo do usuarios-service (Identity-Service - RS256/JWKS, issue #10; email/eventos, issue #15)
# Isola JWT_RSA_PRIVATE_KEY_PEM (multilinha com quebras de linha reais) e RESEND_API_KEY fora do .env compartilhado.
PASSWORD_RESET_ENABLED_VALUE=$(echo "${USUARIOS_EMAIL_JSON}" | jq -r '.password_reset_enabled // "false"')
PASSWORD_RESET_EMAIL_FROM_VALUE=$(echo "${USUARIOS_EMAIL_JSON}" | jq -r '.password_reset_email_from // "Portal B2B <nao-responda@matheus-alves.dev>"')
RESEND_API_KEY_VALUE=$(echo "${USUARIOS_EMAIL_JSON}" | jq -r '.resend_api_key // ""')
EMPRESA_EVENT_ENABLED_VALUE=$(echo "${USUARIOS_EMAIL_JSON}" | jq -r '.empresa_event_enabled // "false"')

{
  printf '# Credenciais exclusivas do usuarios-service (Identity-Service RS256 — issue #10; e-mail/eventos — issue #15)\n'
  printf 'JWT_KEY_ID=%s\n' "${JWT_KEY_ID_VALUE}"
  if [[ -n "${JWT_RSA_PRIVATE_KEY_PEM_VALUE}" ]]; then
    printf 'JWT_RSA_PRIVATE_KEY_PEM="%s"\n' "${JWT_RSA_PRIVATE_KEY_PEM_VALUE}"
  else
    echo "AVISO: rsa_private_key_pem ausente em ${PROJECT_NAME}/${ENVIRONMENT}/auth-jwt; execute terraform apply antes de subir o usuarios-service." >&2
  fi
  printf 'EMPRESA_EVENT_ENABLED=%s\n' "${EMPRESA_EVENT_ENABLED_VALUE}"
  printf 'PASSWORD_RESET_ENABLED=%s\n' "${PASSWORD_RESET_ENABLED_VALUE}"
  printf 'PASSWORD_RESET_EMAIL_FROM="%s"\n' "${PASSWORD_RESET_EMAIL_FROM_VALUE}"
  if [[ -n "${RESEND_API_KEY_VALUE}" ]]; then
    printf 'RESEND_API_KEY=%s\n' "${RESEND_API_KEY_VALUE}"
  fi
} > "${USUARIOS_ENV_FILE}"

chmod 600 "${ENV_FILE}" "${USUARIOS_ENV_FILE}" "${ADMIN_ENV_FILE}"
touch "${TAGS_FILE}"
chmod 600 "${TAGS_FILE}"

echo "==> Arquivos ${ENV_FILE}, ${USUARIOS_ENV_FILE} e ${ADMIN_ENV_FILE} gerados com sucesso (permissão 600, nó=${NODE_NAME})."
