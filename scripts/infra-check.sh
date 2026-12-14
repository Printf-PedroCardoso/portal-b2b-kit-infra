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
    if (
      cd "terraform/envs/${env}" && \
      { [[ -d .terraform ]] || terraform init -backend=false -input=false >/dev/null 2>&1; } && \
      terraform validate >/dev/null 2>&1
    ); then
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

# RFI-14 / CA-07: verificação estática de credenciais literais (fallback quando gitleaks local não está instalado)
if ! grep -En 'DB_PASSWORD=[^$]|JWT_SECRET_KEY=[^$]' services/*/docker-compose.yml >/dev/null 2>&1 \
  && ! grep -rnE --exclude-dir=.git --exclude-dir=.terraform --exclude='*.tfstate*' --exclude='terraform.tfvars' \
       '(AKIA[0-9A-Z]{16}|ASIA[0-9A-Z]{16}|-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----)' \
       scripts/ gateway/ observabilidade/ services/ database/ .github/ docker-compose*.yml .env.example >/dev/null 2>&1; then
  ok "RFI-14 / CA-07: Nenhuma credencial literal ou chave privada detectada nos arquivos versionados"
else
  fail "RFI-14 / CA-07: Possível credencial literal ou chave privada detectada nos arquivos versionados"
fi

if command -v gitleaks >/dev/null 2>&1; then
  if gitleaks detect --no-git --source . >/dev/null 2>&1; then
    ok "CA-07: gitleaks sem achados no workspace"
  else
    fail "CA-07: gitleaks reportou possíveis credenciais"
  fi
else
  echo "  [INFO] gitleaks não instalado localmente (execução obrigatória ativa no CI em .github/workflows/deploy-infra.yml)"
fi

# RNF-25: presença de rotação RDS e validação do intervalo <= 90 dias nos 3 ambientes
if grep -q 'resource "aws_secretsmanager_secret_rotation"' terraform/modules/secrets/main.tf \
  && grep -q 'automatically_after_days' terraform/modules/secrets/main.tf; then
  rot_ok=true
  for env in integracao hml prod; do
    rot_days=$(grep -E '^[[:space:]]*rds_rotation_days[[:space:]]*=' "terraform/envs/${env}/main.tf" | head -n1 | awk -F'=' '{gsub(/[^0-9]/, "", $2); print $2}')
    if [[ -z "${rot_days}" ]] || (( rot_days < 1 || rot_days > 90 )); then
      fail "RNF-25: rds_rotation_days inválido ou > 90 em terraform/envs/${env}/main.tf (valor='${rot_days:-ausente}')"
      rot_ok=false
    fi
  done
  ${rot_ok} && ok "RNF-25: Rotação automática RDS declarada com intervalo <= 90 dias nos 3 ambientes (integracao, hml, prod)"
else
  fail "RNF-25: Recurso aws_secretsmanager_secret_rotation ou automatically_after_days ausente em modules/secrets"
fi

# RNF-21: PgAdmin servers.json e Kafka UI login configurados
if [[ -f database/config/pgadmin_servers.json ]] && grep -q 'AUTH_TYPE: LOGIN_FORM' docker-compose.yml; then
  ok "RFI-13.1 / RNF-21: PgAdmin pré-configurado e Kafka UI com login obrigatório"
else
  fail "RFI-13.1 / RNF-21: Configuração de PgAdmin/Kafka UI incompleta"
fi

# CT-E09 / CONTRACTS.md: validação completa de todos os 31 tópicos de eventos e 9 DLTs (40 tópicos) em init_topics.sh
EXPECTED_TOPICS=(
  "empresa_cadastrada" "produto_cadastrado" "fornecimento_criado" "estoque_atualizado"
  "demanda_criada" "demanda_recorrente_gerada" "modo_negociacao_definido" "leilao_iniciado"
  "lance_realizado" "negociacao_fechada" "pedido_criado" "pedido_atualizado"
  "solicitacao_frete_criada" "cotacao_recebida" "frete_selecionado"
  "tenant_bloqueado" "usuario_bloqueado" "sessao_comprometida" "usuario_cadastrado" "empresa_atualizada" "usuario_atualizado"
  "rastreio_atualizado" "entrega_concluida" "frete_indisponivel" "relogio_ajustado"
  "produto_atualizado" "produto_excluido" "fornecimento_atualizado" "reserva_estoque_recusada"
  "demanda_cancelada" "pedido_temporario_solicitado"
)
EXPECTED_DLTS=(
  "usuarios.dlt" "produtos.dlt" "fornecimentos.dlt" "demanda.dlt" "mercado.dlt"
  "negociacao.dlt" "pedidos.dlt" "logistica.dlt" "transportadoras.dlt"
)
missing_topics=()
for t in "${EXPECTED_TOPICS[@]}" "${EXPECTED_DLTS[@]}"; do
  if ! grep -Fq "\"${t}\"" scripts/init_topics.sh; then
    missing_topics+=("${t}")
  fi
done
if (( ${#missing_topics[@]} == 0 )) && grep -Fq 'cleanup.policy=compact' scripts/init_topics.sh; then
  ok "CT-E09: scripts/init_topics.sh declara integralmente os ${#EXPECTED_TOPICS[@]} tópicos de eventos (incluindo empresa_atualizada e usuario_atualizado compactados) + ${#EXPECTED_DLTS[@]} DLTs (40 tópicos)"
else
  fail "CT-E09: scripts/init_topics.sh sem os tópicos ou cleanup.policy=compact: ${missing_topics[*]}"
fi

# RNF-14: docker-compose.app3.yml atualiza gateway e health-aggregator
if grep -q 'HEALTH_SERVICES:' docker-compose.app3.yml && grep -q 'app3.conf.example' docker-compose.app3.yml; then
  ok "RNF-14: docker-compose.app3.yml integra app3 no Gateway e no health-aggregator"
else
  fail "RNF-14: docker-compose.app3.yml incompleto (gateway/health-aggregator)"
fi

# RFI-05: gateway/nginx.aws.conf tem redirects sem barra final para todos os 7 front-ends
EXPECTED_FE_REDIRECTS=("/usuarios" "/produtos" "/fornecimentos" "/demanda" "/negociacao" "/pedidos" "/logistica")
missing_fe=()
for fe_path in "${EXPECTED_FE_REDIRECTS[@]}"; do
  if ! grep -Eq "location[[:space:]]*=[[:space:]]*${fe_path}[[:space:]]*\{[[:space:]]*return[[:space:]]+301[[:space:]]+${fe_path}/;" gateway/nginx.aws.conf; then
    missing_fe+=("${fe_path}")
  fi
done
if (( ${#missing_fe[@]} == 0 )); then
  ok "RFI-05: gateway/nginx.aws.conf redireciona todos os ${#EXPECTED_FE_REDIRECTS[@]} subcaminhos de front-end (301 com barra final)"
else
  fail "RFI-05: gateway/nginx.aws.conf sem redirect 301 para: ${missing_fe[*]}"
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

  # RNF-11: limite de payload HTTP > 1 MB deve retornar 413
  payload_code=$(dd if=/dev/zero bs=1024 count=1150 2>/dev/null | curl -k -s -o /dev/null -w '%{http_code}' -X POST --data-binary @- https://127.0.0.1:8443/api/v1/pedidos || echo "000")
  if [[ "${payload_code}" == "413" ]]; then
    ok "RNF-11: Payload HTTP > 1 MB rejeitado com HTTP 413"
  else
    fail "RNF-11: Payload > 1 MB retornou HTTP ${payload_code} (esperado 413)"
  fi

  # RNF-23: rate limiting (100 req/s + burst 50 -> excedente retorna 429)
  rate_429=$(seq 1 200 | xargs -P 40 -I{} curl -k -s -o /dev/null -w '%{http_code}\n' https://127.0.0.1:8443/api/v1/pedidos 2>/dev/null | grep -c '^429$' || true)
  if (( rate_429 > 0 )); then
    ok "RNF-23: Rate limiting ativo (${rate_429} respostas HTTP 429 em rajada de 200 reqs)"
  else
    fail "RNF-23: Nenhuma resposta HTTP 429 observada na rajada de 200 reqs"
  fi

  # RNF-21: ferramentas administrativas restritas a 127.0.0.1 e Kafka UI com login
  if command -v docker >/dev/null 2>&1; then
    admin_bind_ok=true
    for cname in portal-b2b-pgadmin portal-b2b-kafka-ui portal-b2b-uptime-kuma; do
      if docker ps --format '{{.Names}}' | grep -qx "${cname}"; then
        bindings=$(docker port "${cname}" 2>/dev/null || true)
        if echo "${bindings}" | grep -qE '0\.0\.0\.0:|:::'; then
          fail "RNF-21: Container ${cname} exposto fora de 127.0.0.1 (${bindings})"
          admin_bind_ok=false
        fi
      fi
    done
    ${admin_bind_ok} && ok "RNF-21: Ferramentas administrativas restritas a 127.0.0.1"
  fi
  kui_code=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8090/ || echo "000")
  if [[ "${kui_code}" == "302" || "${kui_code}" == "401" ]]; then
    ok "RNF-21 / RFI-13.2: Kafka UI exige autenticação (HTTP ${kui_code})"
  else
    fail "RNF-21 / RFI-13.2: Kafka UI retornou HTTP ${kui_code} (esperado 302/401 de login)"
  fi

  # RFI-07 / RNF-20 / RNF-42 / RNF-43 / CT-E07 / CT-E09: Redpanda 3 brokers, TLS/SASL, ISR e Schema Registry BACKWARD
  if command -v docker >/dev/null 2>&1 && docker ps --format '{{.Names}}' | grep -qx 'portal-b2b-rp-0'; then
    RP_USER_CHK="admin"
    RP_PASS_CHK=""
    if [[ -f .env ]]; then
      RP_USER_CHK=$(grep -E '^REDPANDA_SUPERUSER=' .env | head -n1 | cut -d= -f2- | tr -d '\r' || echo "admin")
      RP_PASS_CHK=$(grep -E '^REDPANDA_SUPERUSER_PASSWORD=' .env | head -n1 | cut -d= -f2- | tr -d '\r' || true)
    fi

    # RNF-20: conexão sem TLS deve ser recusada
    if docker exec portal-b2b-rp-0 rpk cluster info --brokers rp-0:9092 --fetch-timeout 3s >/dev/null 2>&1; then
      fail "RNF-20: Redpanda aceitou conexão PLAINTEXT sem TLS/SASL"
    else
      ok "RNF-20: Redpanda recusou conexão sem TLS/SASL"
    fi

    if [[ -n "${RP_PASS_CHK}" ]]; then
      broker_count=$(docker exec portal-b2b-rp-0 rpk cluster info \
        --brokers rp-0:9092,rp-1:9092,rp-2:9092 \
        --tls-enabled --tls-truststore /etc/redpanda/certs/ca.crt \
        --user "${RP_USER_CHK}" --password "${RP_PASS_CHK}" --sasl-mechanism SCRAM-SHA-256 2>/dev/null \
        | awk '/^BROKERS/{f=1;next} /^CLUSTER/{f=0} f && /^[0-9]+/{c++} END{print c+0}')
      if (( broker_count == 3 )); then
        ok "RFI-07 / RNF-42: Cluster Redpanda saudável com 3 brokers via TLS+SCRAM-SHA-256"
      else
        fail "RFI-07 / RNF-42: Esperado 3 brokers Redpanda, encontrados ${broker_count}"
      fi

      topic_desc=$(docker exec portal-b2b-rp-0 rpk topic describe pedido_criado -c \
        --brokers rp-0:9092 --tls-enabled --tls-truststore /etc/redpanda/certs/ca.crt \
        --user "${RP_USER_CHK}" --password "${RP_PASS_CHK}" --sasl-mechanism SCRAM-SHA-256 2>/dev/null || true)
      if echo "${topic_desc}" | grep -q 'min.insync.replicas[[:space:]]*2' \
        && echo "${topic_desc}" | grep -q 'retention.ms[[:space:]]*604800000' \
        && echo "${topic_desc}" | grep -q 'max.message.bytes[[:space:]]*262144'; then
        ok "RNF-11 / RNF-42 / RNF-43: Tópico pedido_criado com min.isr=2, retenção=7d e max.bytes=256KB"
      else
        fail "RNF-11 / RNF-42 / RNF-43: Parâmetros de tópico divergentes em pedido_criado"
      fi
    fi

    sr_compat=$(curl -fsS --max-time 3 http://127.0.0.1:18081/config 2>/dev/null || true)
    if echo "${sr_compat}" | grep -q 'BACKWARD'; then
      ok "CT-E07: Schema Registry configurado com compatibilidade BACKWARD"
    else
      fail "CT-E07: Schema Registry não retornou BACKWARD (${sr_compat})"
    fi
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
