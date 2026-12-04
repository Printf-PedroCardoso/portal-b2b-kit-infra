#!/usr/bin/env bash
# ==============================================================================
# Deploy Automatizado da Stack Completa (Infra + app1 + app2) — RFI-11, CA-13
# Sobe banco, Redpanda 3 nós (TLS/SASL), gateway, health-aggregator, frontends,
# observabilidade e os 9 serviços em app1 e app2, aguardando /health/ready == 200
# em ambas as instâncias sem intervenção manual.
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
TIMEOUT_SECONDS="${DEPLOY_TIMEOUT_SECONDS:-180}"

cd "${REPO_ROOT}"

if [[ ! -f .env ]]; then
  echo "==> Criando .env a partir de .env.example..."
  cp .env.example .env
fi

echo "==> [1/4] Garantindo certificados TLS locais do Redpanda (RNF-20)..."
bash ./scripts/gen_certs.sh

echo "==> [2/4] Subindo infraestrutura e instâncias ativo-ativo app1 e app2..."
docker compose up -d --build

echo "==> [3/4] Aguardando Redpanda e inicializando 27 tópicos + DLTs + Schema Registry BACKWARD..."
for i in $(seq 1 30); do
  if docker exec portal-b2b-rp-0 curl -fsS http://127.0.0.1:9644/v1/status/ready >/dev/null 2>&1; then
    break
  fi
  sleep 2
done
bash ./scripts/init_topics.sh

echo "==> [4/4] Aguardando /health/ready == 200 em app1 e app2 (timeout ${TIMEOUT_SECONDS}s)..."
deadline=$((SECONDS + TIMEOUT_SECONDS))
while (( SECONDS < deadline )); do
  code_all=$(curl -k -s -o /dev/null -w '%{http_code}' https://127.0.0.1:8443/health/ready || echo "000")
  code_app1=$(curl -k -s -o /dev/null -w '%{http_code}' https://127.0.0.1:8443/health/ready/app1 || echo "000")
  code_app2=$(curl -k -s -o /dev/null -w '%{http_code}' https://127.0.0.1:8443/health/ready/app2 || echo "000")

  if [[ "${code_all}" == "200" && "${code_app1}" == "200" && "${code_app2}" == "200" ]]; then
    echo "==> Deploy concluído com sucesso! /health/ready=200 em app1 e app2."
    curl -k -s https://127.0.0.1:8443/version
    echo ""
    exit 0
  fi
  echo "    Aguardando prontidão (global=${code_all}, app1=${code_app1}, app2=${code_app2})..."
  sleep 3
done

echo "ERRO: Timeout aguardando /health/ready == 200 em app1 e app2." >&2
curl -k -s https://127.0.0.1:8443/health/ready || true
echo ""
exit 1
