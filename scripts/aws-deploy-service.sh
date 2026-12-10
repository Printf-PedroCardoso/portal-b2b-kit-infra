#!/usr/bin/env bash
# ==============================================================================
# Atualiza um unico microsservico na EC2 (chamado pelo GitHub Actions via SSM).
# Valida saude real do container (healthcheck + /health/ready ou /health) antes
# de concluir, garantindo rolling update seguro app1 -> app2 (RFI-15, CA-13).
#
# Uso:
#   ./scripts/aws-deploy-service.sh <SERVICE_NAME> <IMAGE_TAG>
# Exemplo:
#   ./scripts/aws-deploy-service.sh produtos-service a1b2c3d
# ==============================================================================

set -euo pipefail

SERVICE_NAME="${1:?Informe o SERVICE_NAME (ex: produtos-service)}"
IMAGE_TAG="${2:?Informe a IMAGE_TAG (ex: hash do commit)}"
APP_DIR="/opt/portal-b2b"
ENV_FILE="${APP_DIR}/.env"
TAGS_FILE="${APP_DIR}/.env.tags"
HEALTH_WAIT_SECONDS="${DEPLOY_HEALTH_WAIT_SECONDS:-60}"

# Allowlist de servicos permitidos e suas portas oficiais (SW-04)
case "${SERVICE_NAME}" in
  frontends)               TAG_VAR="TAG_FRONTENDS";               SVC_PORT="80" ;;
  usuarios-service)        TAG_VAR="TAG_USUARIOS_SERVICE";        SVC_PORT="8101" ;;
  produtos-service)        TAG_VAR="TAG_PRODUTOS_SERVICE";        SVC_PORT="8102" ;;
  fornecimentos-service)   TAG_VAR="TAG_FORNECIMENTOS_SERVICE";   SVC_PORT="8103" ;;
  demanda-service)         TAG_VAR="TAG_DEMANDA_SERVICE";         SVC_PORT="8104" ;;
  mercado-service)         TAG_VAR="TAG_MERCADO_SERVICE";         SVC_PORT="8105" ;;
  negociacao-service)      TAG_VAR="TAG_NEGOCIACAO_SERVICE";      SVC_PORT="8106" ;;
  pedidos-service)         TAG_VAR="TAG_PEDIDOS_SERVICE";         SVC_PORT="8107" ;;
  logistica-service)       TAG_VAR="TAG_LOGISTICA_SERVICE";       SVC_PORT="8108" ;;
  transportadoras-service) TAG_VAR="TAG_TRANSPORTADORAS_SERVICE"; SVC_PORT="8109" ;;
  *)
    echo "ERRO: Servico '${SERVICE_NAME}' nao esta na lista permitida." >&2
    exit 1
    ;;
esac

if [[ ! -f "${ENV_FILE}" ]]; then
  echo "ERRO: ${ENV_FILE} nao encontrado. Execute aws-sync-env.sh primeiro." >&2
  exit 1
fi

cd "${APP_DIR}"
mkdir -p "${APP_DIR}/certs/redpanda"

# Serializa deploys concorrentes do mesmo servico nesta instancia (defesa em profundidade, issue #17)
if command -v flock >/dev/null 2>&1; then
  SVC_LOCK_FILE="/tmp/portal-b2b-deploy-${SERVICE_NAME}.lock"
  exec 9>"${SVC_LOCK_FILE}"
  if ! flock -w 180 9; then
    echo "ERRO: Timeout (180s) aguardando lock de deploy em andamento para ${SERVICE_NAME}." >&2
    exit 1
  fi
fi

# Extrai variaveis sem dar 'source' no .env
# (evita erro de shell caso senhas/JWT contenham caracteres especiais como ; & $ !)
AWS_REGION=$(grep -E '^AWS_REGION=' "${ENV_FILE}" | head -n1 | cut -d'=' -f2- | tr -d "\"'")
ECR_REGISTRY=$(grep -E '^ECR_REGISTRY=' "${ENV_FILE}" | head -n1 | cut -d'=' -f2- | tr -d "\"'")
HEALTH_STRICT_MODE=$(grep -E '^HEALTH_STRICT_MODE=' "${ENV_FILE}" | head -n1 | cut -d'=' -f2- | tr -d "\"'" || echo "false")

echo "==> [$(hostname)] Fazendo login no Amazon ECR (${ECR_REGISTRY})..."
aws ecr get-login-password --region "${AWS_REGION}" \
  | docker login --username AWS --password-stdin "${ECR_REGISTRY}"

# Protege escrita concorrente em .env.tags quando multiplos servicos fazem deploy simultaneo
update_tags_file() {
  touch "${TAGS_FILE}"
  chmod 600 "${TAGS_FILE}"
  if grep -q "^${TAG_VAR}=" "${TAGS_FILE}"; then
    sed -i "s|^${TAG_VAR}=.*|${TAG_VAR}=${IMAGE_TAG}|" "${TAGS_FILE}"
  else
    echo "${TAG_VAR}=${IMAGE_TAG}" >> "${TAGS_FILE}"
  fi
}

if command -v flock >/dev/null 2>&1; then
  (
    flock -w 60 8 || { echo "ERRO: Timeout aguardando lock de ${TAGS_FILE}." >&2; exit 1; }
    update_tags_file
  ) 8>"/tmp/portal-b2b-env-tags.lock"
else
  update_tags_file
fi

echo "==> [$(hostname)] Baixando imagem ${ECR_REGISTRY}/portal-b2b/${SERVICE_NAME}:${IMAGE_TAG}..."
docker compose -f docker-compose.aws.yml --env-file "${ENV_FILE}" --env-file "${TAGS_FILE}" pull "${SERVICE_NAME}"

echo "==> [$(hostname)] Subindo container ${SERVICE_NAME}..."
docker compose -f docker-compose.aws.yml --env-file "${ENV_FILE}" --env-file "${TAGS_FILE}" up -d --no-deps --force-recreate "${SERVICE_NAME}"

# Aguarda prontidao real antes de liberar o rolling update para o proximo no (RFI-15, RNF-05)
echo "==> [$(hostname)] Validando prontidao de ${SERVICE_NAME} (timeout ${HEALTH_WAIT_SECONDS}s)..."
READY=false
DEADLINE=$((SECONDS + HEALTH_WAIT_SECONDS))

while (( SECONDS < DEADLINE )); do
  STATE=$(docker inspect -f '{{.State.Status}}' "${SERVICE_NAME}" 2>/dev/null || echo "missing")
  if [[ "${STATE}" != "running" ]]; then
    echo "    [${SERVICE_NAME}] Estado atual: ${STATE}..."
    sleep 3
    continue
  fi

  HEALTH_STATUS=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "${SERVICE_NAME}" 2>/dev/null || echo "none")
  if [[ "${HEALTH_STATUS}" == "healthy" ]]; then
    READY=true
    break
  fi

  # Sonda HTTP direta de prontidao (permite validar mesmo antes do intervalo completo do healthcheck Docker)
  if [[ "${SERVICE_NAME}" == "frontends" ]]; then
    if docker exec "${SERVICE_NAME}" sh -c "wget -qO- http://127.0.0.1:${SVC_PORT}/ >/dev/null 2>&1 || curl -fsS http://127.0.0.1:${SVC_PORT}/ >/dev/null 2>&1" 2>/dev/null; then
      READY=true
      break
    fi
  else
    if docker exec "${SERVICE_NAME}" sh -c "
      curl -fsS http://127.0.0.1:${SVC_PORT}/health/ready >/dev/null 2>&1 ||
      curl -fsS http://127.0.0.1:${SVC_PORT}/health >/dev/null 2>&1 ||
      wget -qO- http://127.0.0.1:${SVC_PORT}/health/ready >/dev/null 2>&1 ||
      wget -qO- http://127.0.0.1:${SVC_PORT}/health >/dev/null 2>&1 ||
      python3 -c \"import urllib.request; urllib.request.urlopen('http://127.0.0.1:${SVC_PORT}/health', timeout=2)\" >/dev/null 2>&1
    " 2>/dev/null; then
      READY=true
      break
    fi
  fi

  sleep 3
done

echo "==> [$(hostname)] Status do container:"
docker ps --filter "name=^/${SERVICE_NAME}$" --format "table {{.Names}}\t{{.Status}}\t{{.Image}}"

echo "==> [$(hostname)] Ultimas 40 linhas de log de ${SERVICE_NAME}:"
docker logs --tail 40 "${SERVICE_NAME}" 2>&1 || true

if [[ "${READY}" != "true" ]]; then
  echo "ERRO: Container ${SERVICE_NAME} nao ficou saudavel dentro de ${HEALTH_WAIT_SECONDS}s!" >&2
  exit 1
fi

# Em modo estrito (producao/entrega), valida tambem /health/ready agregado no gateway local (RFI-15, RNF-05)
if [[ "${HEALTH_STRICT_MODE}" == "true" ]]; then
  echo "==> [$(hostname)] HEALTH_STRICT_MODE=true: validando GET http://127.0.0.1:8080/health/ready..."
  GW_OK=false
  for _ in $(seq 1 10); do
    if curl -fsS --max-time 4 http://127.0.0.1:8080/health/ready >/dev/null 2>&1; then
      GW_OK=true
      break
    fi
    sleep 2
  done
  if [[ "${GW_OK}" != "true" ]]; then
    echo "ERRO: Gateway local /health/ready nao retornou 200 apos deploy de ${SERVICE_NAME}!" >&2
    curl -s --max-time 4 http://127.0.0.1:8080/health/ready || true
    exit 1
  fi
fi

echo "==> [$(hostname)] Deploy de ${SERVICE_NAME}:${IMAGE_TAG} concluido e validado com sucesso!"
