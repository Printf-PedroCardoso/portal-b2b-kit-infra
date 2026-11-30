#!/usr/bin/env bash
# ==============================================================================
# Aplica as migracoes oficiais do Grupo 5 (Logistica e Transportadoras) no RDS
# ou PostgreSQL local como role portal_ddl (issue #5).
#
# O que este script faz:
#   1. Remove as tabelas de exemplo antigas do kit nos schemas logistica e
#      transportadoras (que conflitam com 001_estrutura.sql).
#   2. Baixa e aplica, em ordem, as migracoes 001..008 (logistica-service) e
#      001..005 (transportadoras-service) do repositorio oficial do Grupo 5.
#   3. Aplica os seeds de demonstracao 900 e 901 (transportadoras simuladas e
#      frota ficticia). O 902 NAO e aplicado (empresas reais vem via evento).
#
# Uso na EC2 (usa /opt/portal-b2b/.env e Secrets Manager automaticamente):
#   ./scripts/aws-migrate-logistica.sh
#
# Opcoes:
#   --skip-drop   Nao executa DROP TABLE das tabelas de exemplo antigas
#   --no-seeds    Nao aplica os seeds 900 e 901
#   --ref <ref>   Branch/tag/commit do repo do Grupo 5 (padrao: main)
# ==============================================================================

set -euo pipefail

REPO_RAW_BASE="https://raw.githubusercontent.com/ArrozbR/portal-b2b-logistica-transporte"
REPO_REF="main"
DROP_LEGACY=true
APPLY_SEEDS=true
APP_DIR="/opt/portal-b2b"
ENV_FILE="${APP_DIR}/.env"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-drop)
      DROP_LEGACY=false
      shift
      ;;
    --no-seeds)
      APPLY_SEEDS=false
      shift
      ;;
    --ref)
      REPO_REF="${2:?Informe uma ref apos --ref}"
      shift 2
      ;;
    -h|--help)
      sed -n '2,23p' "$0"
      exit 0
      ;;
    *)
      echo "ERRO: Opcao desconhecida: $1" >&2
      exit 1
      ;;
  esac
done

# Le variaveis de /opt/portal-b2b/.env sem usar `source` (evita falhas com caracteres especiais em senhas)
get_env() {
  grep -E "^${1}=" "${ENV_FILE}" | head -n1 | cut -d'=' -f2-
}

if [[ -f "${ENV_FILE}" ]]; then
  RDS_HOST="${RDS_HOST:-$(get_env RDS_HOST || true)}"
  DB_PORT="${DB_PORT:-$(get_env DB_PORT || true)}"
  DB_NAME="${DB_NAME:-$(get_env DB_NAME || true)}"
  DB_ADMIN_USER="${DB_ADMIN_USER:-$(get_env DB_ADMIN_USER || true)}"
  DB_ADMIN_PASSWORD="${DB_ADMIN_PASSWORD:-$(get_env DB_ADMIN_PASSWORD || true)}"
  AWS_REGION="${AWS_REGION:-$(get_env AWS_REGION || true)}"
  ENVIRONMENT="${ENVIRONMENT:-$(get_env ENVIRONMENT || true)}"
fi

DB_HOST="${DB_HOST:-${RDS_HOST:-localhost}}"
DB_PORT="${DB_PORT:-5432}"
DB_NAME="${DB_NAME:-portal_b2b}"
AWS_REGION="${AWS_REGION:-us-east-2}"
ENVIRONMENT="${ENVIRONMENT:-integracao}"
PROJECT_NAME="portal-b2b"

# Obtem credenciais de portal_ddl (env -> AWS Secrets Manager -> fallback admin + SET ROLE)
USE_SET_ROLE=false
if [[ -n "${DB_DDL_PASSWORD:-}" ]]; then
  PGUSER="${DB_DDL_USER:-portal_ddl}"
  PGPASSWORD="${DB_DDL_PASSWORD}"
elif command -v aws >/dev/null 2>&1 && [[ "${DB_HOST}" != "localhost" && "${DB_HOST}" != "127.0.0.1" ]]; then
  echo "==> Buscando credenciais de portal_ddl no AWS Secrets Manager (${PROJECT_NAME}/${ENVIRONMENT}/database)..."
  DB_JSON=$(aws secretsmanager get-secret-value \
    --region "${AWS_REGION}" \
    --secret-id "${PROJECT_NAME}/${ENVIRONMENT}/database" \
    --query SecretString --output text)
  PGUSER=$(echo "${DB_JSON}" | jq -r '.ddl_user // "portal_ddl"')
  PGPASSWORD=$(echo "${DB_JSON}" | jq -r '.ddl_password')
else
  PGUSER="${DB_ADMIN_USER:-portal_admin}"
  PGPASSWORD="${DB_ADMIN_PASSWORD:-AdminMasterPass2026!#}"
  USE_SET_ROLE=true
fi

if [[ "${DB_HOST}" != "localhost" && "${DB_HOST}" != "127.0.0.1" ]]; then
  export PGSSLMODE="${PGSSLMODE:-require}"
else
  export PGSSLMODE="${PGSSLMODE:-prefer}"
fi

export PGHOST="${DB_HOST}"
export PGPORT="${DB_PORT}"
export PGDATABASE="${DB_NAME}"
export PGUSER
export PGPASSWORD

LOGISTICA_MIGRATIONS=(
  "services/logistica-service/migracoes/001_estrutura.sql"
  "services/logistica-service/migracoes/002_escolha_notificacoes_cancelamento.sql"
  "services/logistica-service/migracoes/003_entrega_e_rastreio.sql"
  "services/logistica-service/migracoes/004_ocorrencias.sql"
  "services/logistica-service/migracoes/005_pedido_aguardando.sql"
  "services/logistica-service/migracoes/006_nova_rodada.sql"
  "services/logistica-service/migracoes/007_correlacao_128.sql"
  "services/logistica-service/migracoes/008_tipo_ocorrencia.sql"
)

TRANSPORTADORAS_MIGRATIONS=(
  "services/transportadoras-service/migracoes/001_estrutura.sql"
  "services/transportadoras-service/migracoes/002_motoristas_veiculos_viagens.sql"
  "services/transportadoras-service/migracoes/003_cotacao_digitada_e_ranking.sql"
  "services/transportadoras-service/migracoes/004_correlacao_128.sql"
  "services/transportadoras-service/migracoes/005_entrega_desejada.sql"
)

SEED_FILES=(
  "services/transportadoras-service/migracoes/900_seed_desenvolvimento.sql"
  "services/transportadoras-service/migracoes/901_seed_frota_desenvolvimento.sql"
)

run_sql_stream() {
  if [[ "${USE_SET_ROLE}" == "true" ]]; then
    { echo "SET ROLE portal_ddl;"; cat; } | psql -v ON_ERROR_STOP=1
  else
    psql -v ON_ERROR_STOP=1
  fi
}

echo "==> Conectando em ${PGHOST}:${PGPORT}/${PGDATABASE} como ${PGUSER} (set_role=${USE_SET_ROLE})..."

if [[ "${DROP_LEGACY}" == "true" ]]; then
  echo "==> Removendo tabelas de exemplo antigas dos schemas logistica e transportadoras..."
  run_sql_stream <<'SQL'
DROP TABLE IF EXISTS
  logistica.solicitacao_frete,
  logistica.cotacao,
  logistica.idempotency_keys,
  logistica.processed_events,
  transportadoras.transportadora,
  transportadoras.regra_cotacao,
  transportadoras.processed_events
CASCADE;
SQL
fi

apply_remote_sql() {
  local rel_path="$1"
  local url="${REPO_RAW_BASE}/${REPO_REF}/${rel_path}"
  echo "--> Aplicando ${rel_path}..."
  curl -fsSL "${url}" | run_sql_stream
}

echo "==> Aplicando migracoes do logistica-service (001..008)..."
for f in "${LOGISTICA_MIGRATIONS[@]}"; do
  apply_remote_sql "${f}"
done

echo "==> Aplicando migracoes do transportadoras-service (001..005)..."
for f in "${TRANSPORTADORAS_MIGRATIONS[@]}"; do
  apply_remote_sql "${f}"
done

if [[ "${APPLY_SEEDS}" == "true" ]]; then
  echo "==> Aplicando seeds de demonstracao (900 e 901)..."
  for f in "${SEED_FILES[@]}"; do
    apply_remote_sql "${f}"
  done
fi

echo "==> Migracoes de Logistica e Transportadoras concluidas com sucesso!"
