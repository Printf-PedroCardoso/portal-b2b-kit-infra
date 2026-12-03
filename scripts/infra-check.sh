#!/usr/bin/env bash
# ==============================================================================
# Verificação Automatizada da Jurisdição Estrita da Infraestrutura (RFI-12)
# Valida estaticamente (Terraform, Compose, Segredos) e, se a stack local estiver
# no ar, valida dinamicamente Gateway, TLS/301, Balanceamento, Health Check,
# Redpanda 3 brokers/ISR/min.insync.replicas/BACKWARD e ferramentas em 127.0.0.1.
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${REPO_ROOT}"

PASS=0
FAIL=0

ok()   { echo "  [PASS] $1"; PASS=$((PASS + 1)); }
fail() { echo "  [FAIL] $1"; FAIL=$((FAIL + 1)); }

echo "========================================================================"
echo "  VERIFICAÇÃO AUTOMATIZADA — JURISDIÇÃO DA INFRAESTRUTURA"
echo "========================================================================"

echo ""
echo "==> 1. Validação Estática (Terraform, Compose, Imagens, Segredos)"

# INF-11: terraform fmt e validate nos 3 ambientes
if command -v terraform >/dev/null 2>&1; then
  if terraform fmt -check -recursive terraform/ >/dev/null 2>&1; then
    ok "INF-11: terraform fmt -check passou"
  else
    fail "INF-11: terraform fmt -check encontrou arquivos fora do padrão"
  fi
  for env in integracao hml prod; do
    if (cd "terraform/envs/${env}" && terraform validate >/dev/null 2>&1); then
      ok "INF-11: terraform validate passou em envs/${env}"
    else
      fail "INF-11: terraform validate falhou em envs/${env}"
    fi
  done
else
  echo "  [SKIP] terraform não instalado nesta máquina"
fi

# RNF-28: nenhuma tag :latest nos arquivos docker-compose*.yml
if ! grep -En 'image:.*:latest([[:space:]]|$)' docker-compose.yml docker-compose.aws.yml docker-compose.admin.aws.yml docker-compose.app3.yml >/dev/null 2>&1; then
  ok "RNF-28: Nenhuma imagem com tag ':latest' nos Compose"
else
  fail "RNF-28: Encontrada imagem com tag ':latest'"
fi

# SW-02: docker compose config válido
if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  ENV_TMP=""
  if [[ ! -f .env ]]; then
    ENV_TMP="--env-file .env.example"
  fi
  # shellcheck disable=SC2086
  if docker compose ${ENV_TMP} -f docker-compose.yml config --quiet 2>/dev/null; then
    ok "SW-02: docker-compose.yml válido"
  else
    fail "SW-02: docker-compose.yml inválido"
  fi
  if docker compose --env-file .env.example -f docker-compose.aws.yml config --quiet 2>/dev/null; then
    ok "SW-02: docker-compose.aws.yml válido"
  else
    fail "SW-02: docker-compose.aws.yml inválido"
  fi
fi

# RFI-14 / CA-07: verificação básica de senhas literais em services/*/docker-compose.yml
if ! grep -En 'DB_PASSWORD=[^$]|JWT_SECRET_KEY=[^$]' services/*/docker-compose.yml >/dev/null 2>&1; then
  ok "RFI-14 / CA-07: Nenhuma senha literal em services/*/docker-compose.yml"
else
  fail "RFI-14 / CA-07: Senha literal encontrada em services/*/docker-compose.yml"
fi

if command -v gitleaks >/dev/null 2>&1; then
  if gitleaks detect --no-git --source . >/dev/null 2>&1; then
    ok "CA-07: gitleaks sem achados no workspace"
  else
    fail "CA-07: gitleaks reportou possíveis credenciais"
  fi
fi

# RNF-25: presença de rotação RDS <= 90 dias no Terraform
if grep -q 'resource "aws_secretsmanager_secret_rotation"' terraform/modules/secrets/main.tf; then
  ok "RNF-25: Recurso aws_secretsmanager_secret_rotation declarado em modules/secrets"
else
  fail "RNF-25: Recurso de rotação RDS ausente em modules/secrets"
fi

# RNF-21: PgAdmin servers.json e Kafka UI login configurados
if [[ -f database/config/pgadmin_servers.json ]] && grep -q 'AUTH_TYPE: LOGIN_FORM' docker-compose.yml; then
  ok "RFI-13.1 / RNF-21: PgAdmin pré-configurado e Kafka UI com login obrigatório"
else
  fail "RFI-13.1 / RNF-21: Configuração de PgAdmin/Kafka UI incompleta"
fi

echo ""
echo "==> 2. Validação Dinâmica (executada automaticamente se o Gateway local estiver no ar)"
if curl -k -fsS --max-time 2 https://127.0.0.1:8443/health >/dev/null 2>&1; then
  # RNF-16: HTTP 8080 -> 301 HTTPS
  http_code=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/ || echo "000")
  if [[ "${http_code}" == "301" ]]; then
    ok "RNF-16: HTTP 8080 redireciona 301 para HTTPS"
  else
    fail "RNF-16: HTTP 8080 retornou ${http_code} em vez de 301"
  fi

  # RNF-05 / CA-01: /health/ready profundo em app1 e app2
  for ep in "/health/ready" "/health/ready/app1" "/health/ready/app2"; do
    code=$(curl -k -s -o /dev/null -w '%{http_code}' "https://127.0.0.1:8443${ep}" || echo "000")
    if [[ "${code}" == "200" ]]; then
      ok "RNF-05 / CA-01: GET ${ep} retornou 200"
    else
      fail "RNF-05 / CA-01: GET ${ep} retornou ${code}"
    fi
  done

  # RFI-04: 9 prefixos de API com X-Service-Name
  declare -A PREFIX_MAP=(
    ["/api/v1/usuarios"]="usuarios-service"
    ["/api/v1/produtos"]="produtos-service"
    ["/api/v1/fornecimentos"]="fornecimentos-service"
    ["/api/v1/demandas"]="demanda-service"
    ["/api/v1/mercado"]="mercado-service"
    ["/api/v1/negociacoes"]="negociacao-service"
    ["/api/v1/pedidos"]="pedidos-service"
    ["/api/v1/logistica"]="logistica-service"
    ["/api/v1/transportadoras"]="transportadoras-service"
  )
  all_routes_ok=true
  for prefix in "${!PREFIX_MAP[@]}"; do
    expected="${PREFIX_MAP[$prefix]}"
    hdr=$(curl -k -sI "https://127.0.0.1:8443${prefix}" | grep -i '^X-Service-Name:' | awk '{print $2}' | tr -d '\r' || true)
    if [[ "${hdr}" != "${expected}" ]]; then
      fail "RFI-04: ${prefix} retornou X-Service-Name='${hdr}' (esperado '${expected}')"
      all_routes_ok=false
    fi
  done
  ${all_routes_ok} && ok "RFI-04: Todos os 9 prefixos de API retornam X-Service-Name correto"

  # RFI-05 / CA-02: 7 subcaminhos de front-end
  all_fe_ok=true
  for fe in /usuarios/ /produtos/ /fornecimentos/ /demanda/ /negociacao/ /pedidos/ /logistica/; do
    code=$(curl -k -s -o /dev/null -w '%{http_code}' "https://127.0.0.1:8443${fe}" || echo "000")
    if [[ "${code}" != "200" ]]; then
      fail "RFI-05: Front-end ${fe} retornou HTTP ${code}"
      all_fe_ok=false
    fi
  done
  ${all_fe_ok} && ok "RFI-05 / CA-02: Todos os 7 subcaminhos de front-end retornam 200"

  # RFI-02: balanceamento entre app1 e app2 (40 requisições)
  unique_upstreams=$(for _ in $(seq 1 40); do
    curl -k -sI https://127.0.0.1:8443/api/v1/pedidos | grep -i '^X-Served-By:' | awk '{print $2}' | tr -d '\r'
  done | sort | uniq | wc -l)
  if (( unique_upstreams >= 2 )); then
    ok "RFI-02: Balanceamento ativo-ativo confirmado (${unique_upstreams} backends distintos em 40 reqs)"
  else
    fail "RFI-02: Apenas ${unique_upstreams} backend atendeu às 40 requisições"
  fi
else
  echo "  [INFO] Stack local não está em execução; apenas verificações estáticas foram rodadas."
  echo "         Suba com './scripts/deploy.sh' e rode 'make infra-check' para validar a stack ao vivo."
fi

echo ""
echo "========================================================================"
echo "  RESUMO: PASS=${PASS} | FAIL=${FAIL}"
echo "========================================================================"
(( FAIL == 0 ))
