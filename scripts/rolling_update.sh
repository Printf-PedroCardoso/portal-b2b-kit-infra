#!/usr/bin/env bash
# ==============================================================================
# Rolling Update Zero-Downtime entre app1 e app2 — RFI-15, CA-13
# Atualiza app1 para <VERSAO>, aguarda /health/ready/app1 == 200 e /version,
# depois atualiza app2 e confirma versão idêntica em ambas as instâncias.
# Suporta rollback executando novamente com a versão anterior.
#
# Uso:
#   ./scripts/rolling_update.sh <versao>
# Exemplo:
#   ./scripts/rolling_update.sh 1.1.0
#   ./scripts/rolling_update.sh 1.0.0   # rollback
# ==============================================================================

set -euo pipefail

NEW_VERSION="${1:?Informe a versão desejada (ex: ./scripts/rolling_update.sh 1.1.0)}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
TIMEOUT_SECONDS="${ROLLING_TIMEOUT_SECONDS:-120}"

cd "${REPO_ROOT}"

if [[ ! -f .env ]]; then
  echo "ERRO: .env não encontrado. Execute ./scripts/deploy.sh primeiro." >&2
  exit 1
fi

APP1_SERVICES=(
  app1-usuarios app1-produtos app1-fornecimentos app1-demanda
  app1-mercado app1-negociacao app1-pedidos app1-logistica app1-transportadoras
)

APP2_SERVICES=(
  app2-usuarios app2-produtos app2-fornecimentos app2-demanda
  app2-mercado app2-negociacao app2-pedidos app2-logistica app2-transportadoras
)

wait_instance_ready() {
  local inst="$1"
  local deadline=$((SECONDS + TIMEOUT_SECONDS))
  echo "==> Aguardando /health/ready/${inst} == 200..."
  while (( SECONDS < deadline )); do
    local code
    code=$(curl -k -s -o /dev/null -w '%{http_code}' "https://127.0.0.1:8443/health/ready/${inst}" || echo "000")
    if [[ "${code}" == "200" ]]; then
      echo "    [${inst}] Saudável (/health/ready/${inst} = 200)."
      return 0
    fi
    sleep 2
  done
  echo "ERRO: Instância '${inst}' não ficou saudável dentro de ${TIMEOUT_SECONDS}s!" >&2
  return 1
}

verify_instance_version() {
  local inst="$1"
  local expected="$2"
  local container="${inst}-pedidos"
  local actual
  actual=$(docker exec "${container}" python3 -c "import urllib.request, json; print(json.loads(urllib.request.urlopen('http://127.0.0.1:8107/version', timeout=2).read())['version'])" 2>/dev/null || echo "unknown")
  if [[ "${actual}" != "${expected}" ]]; then
    echo "ERRO: Versão divergente em ${inst}: esperado='${expected}', obtido='${actual}'." >&2
    return 1
  fi
  echo "    [${inst}] Versão confirmada: ${actual}."
}

# Atualiza APP_VERSION no .env para persistência e repetibilidade (CA-13)
if grep -q '^APP_VERSION=' .env; then
  sed -i "s|^APP_VERSION=.*|APP_VERSION=${NEW_VERSION}|" .env
else
  echo "APP_VERSION=${NEW_VERSION}" >> .env
fi

echo "==> [1/3] Rolling Update em app1 -> versão ${NEW_VERSION} (app2 absorve tráfego sem 5xx)..."
APP_VERSION="${NEW_VERSION}" docker compose up -d --no-deps --force-recreate "${APP1_SERVICES[@]}"
wait_instance_ready "app1"
verify_instance_version "app1" "${NEW_VERSION}"

echo "==> [2/3] Rolling Update em app2 -> versão ${NEW_VERSION} (app1 absorve tráfego sem 5xx)..."
APP_VERSION="${NEW_VERSION}" docker compose up -d --no-deps --force-recreate "${APP2_SERVICES[@]}"
wait_instance_ready "app2"
verify_instance_version "app2" "${NEW_VERSION}"

echo "==> [3/3] Atualizando metadado de versão no health-aggregator..."
APP_VERSION="${NEW_VERSION}" docker compose up -d --no-deps --force-recreate health-aggregator
wait_instance_ready "app1"
wait_instance_ready "app2"

echo "==> Rolling update concluído com sucesso! Versão ativa em app1 e app2: ${NEW_VERSION}"
curl -k -s https://127.0.0.1:8443/version
echo ""
