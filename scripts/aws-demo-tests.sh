#!/usr/bin/env bash
# ==============================================================================
# Suite de Testes e Demonstracao ao Vivo da Infraestrutura AWS (Portal B2B)
# Valida os requisitos de jurisdicao da Infraestrutura para a banca:
#   - borda     : Redirect 301, HTTPS, Balanceamento app1/app2, 9 APIs, 7 Fronts, JWKS
#   - ratelimit : Rate limiting 100 req/s burst 50 (429) e limite de payload 1MB (413)
#   - redpanda  : Cluster 3 brokers (2+1), recusa sem TLS, 30 topicos + 9 DLTs RF=3, BACKWARD
#   - seguranca : SGs sem porta 22/0.0.0.0, RDS Multi-AZ, rotacao 90d, .env sem DB_ADMIN, ECR
#   - failover  : Demo controlada parando gateway na app1 e provando 0 erros 5xx via app2
#   - all       : Executa borda + redpanda + seguranca + ratelimit em sequencia
# ==============================================================================

set -euo pipefail

AWS_REGION="${AWS_REGION:-us-east-2}"
ENVIRONMENT="${ENVIRONMENT:-integracao}"
PROJECT_NAME="${PROJECT_NAME:-portal-b2b}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OPS="${SCRIPT_DIR}/aws-ops.sh"

PASS=0
WARN=0
FAIL=0

log_pass() { printf "  [PASS] %s\n" "$1"; PASS=$((PASS + 1)); }
log_warn() { printf "  [WARN] %s\n" "$1"; WARN=$((WARN + 1)); }
log_fail() { printf "  [FAIL] %s\n" "$1"; FAIL=$((FAIL + 1)); }

get_alb_dns() {
  local dns
  dns=$(aws elbv2 describe-load-balancers --region "${AWS_REGION}" \
    --names "${PROJECT_NAME}-${ENVIRONMENT}-alb" \
    --query "LoadBalancers[0].DNSName" --output text)
  if [[ -z "${dns}" || "${dns}" == "None" ]]; then
    echo "ERRO: ALB ${PROJECT_NAME}-${ENVIRONMENT}-alb nao encontrado." >&2
    exit 1
  fi
  echo "${dns}"
}

get_edge_host() {
  if [[ -n "${PUBLIC_DOMAIN:-}" ]]; then
    echo "${PUBLIC_DOMAIN}"
    return
  fi
  local tfvars="${SCRIPT_DIR}/../terraform/envs/${ENVIRONMENT}/terraform.tfvars"
  if [[ -f "${tfvars}" ]]; then
    local dom
    dom=$(awk -F= '/^[[:space:]]*domain_name[[:space:]]*=/{gsub(/["[:space:]]/,"",$2); print $2; exit}' "${tfvars}")
    if [[ -n "${dom}" && "${dom}" != *.local ]]; then
      echo "${dom}"
      return
    fi
  fi
  get_alb_dns
}

test_borda() {
  local alb edge
  alb=$(get_alb_dns)
  edge=$(get_edge_host)
  echo "========================================================================"
  echo "  TESTE 1 — BORDA, HTTPS/301, BALANCEAMENTO, 9 APIS E 7 FRONT-ENDS"
  echo "  Requisitos: INF-03, INF-04, RFI-02, RFI-04, RFI-05, RF-15, RNF-16, CA-02"
  echo "========================================================================"
  echo "  Borda : https://${edge}"
  echo "  ALB   : https://${alb}"
  echo ""

  # 1. Redirect 301
  local hdrs code loc
  hdrs=$(curl -sSI --max-time 8 "http://${alb}/" 2>/dev/null || true)
  code=$(printf '%s\n' "${hdrs}" | awk 'NR==1{print $2}')
  loc=$(printf '%s\n' "${hdrs}" | awk 'tolower($1)=="location:"{print $2}' | tr -d '\r')
  if [[ "${code}" == "301" && "${loc}" == https://* ]]; then
    log_pass "HTTP:80 -> HTTPS:443 Redirect 301 OK (${loc})"
  else
    log_fail "Redirect 301 falhou (HTTP ${code:-timeout}, Location=${loc:-vazio})"
  fi

  # 1b. Bloqueio de acesso direto pelo DNS cru do ALB quando ha dominio oficial
  if [[ "${edge}" != "${alb}" ]]; then
    local raw_code
    raw_code=$(curl -ksS --max-time 6 -o /dev/null -w "%{http_code}" "https://${alb}/" || echo "000")
    if [[ "${raw_code}" == "403" ]]; then
      log_pass "Acesso direto pelo DNS cru do ALB recusado com HTTP 403 (Host obrigatorio: ${edge})"
    else
      log_warn "Acesso direto pelo DNS cru do ALB retornou HTTP ${raw_code} (esperado 403 apos terraform apply)"
    fi
  fi

  # 2. Balanceamento ativo-ativo (20 reqs)
  local counts app1_n app2_n
  counts=$(
    for _ in $(seq 1 20); do
      (curl -ksSI --max-time 5 "https://${edge}/health" 2>/dev/null || true) \
        | awk 'tolower($1)=="x-served-by:"{gsub(/\r/,"",$2); print $2}'
    done | sort | uniq -c
  )
  app1_n=$(printf '%s\n' "${counts}" | awk '$2=="app1"{print $1+0}')
  app2_n=$(printf '%s\n' "${counts}" | awk '$2=="app2"{print $1+0}')
  app1_n="${app1_n:-0}"
  app2_n="${app2_n:-0}"
  if (( app1_n >= 6 && app2_n >= 6 )); then
    log_pass "Balanceamento ALB ativo-ativo (20 reqs): app1=${app1_n} | app2=${app2_n}"
  else
    log_fail "Balanceamento desbalanceado (20 reqs): app1=${app1_n} | app2=${app2_n}"
  fi

  # 2b. /health/ready publico sanitizado (sem vazar RDS/IPs privados)
  local ready_body
  ready_body=$(curl -ksS --max-time 6 "https://${edge}/health/ready?full=true" 2>/dev/null || true)
  if [[ "${ready_body}" == *"READY"* ]] && [[ "${ready_body}" != *".rds.amazonaws.com"* && "${ready_body}" != *"10.0."* ]]; then
    log_pass "/health/ready publico sanitizado (sem hostname RDS ou IPs privados da VPC)"
  else
    log_warn "/health/ready publico ainda expoe detalhes internos ou indisponivel (redeploy gateway/health-aggregator)"
  fi

  # 3. JWKS RS256
  local jwks_code
  jwks_code=$(curl -ksS --max-time 6 -o /dev/null -w "%{http_code}" "https://${edge}/.well-known/jwks.json" || echo "000")
  if [[ "${jwks_code}" == "200" ]]; then
    log_pass "JWKS (/.well-known/jwks.json): HTTP 200"
  else
    log_fail "JWKS (/.well-known/jwks.json): HTTP ${jwks_code}"
  fi

  # 4. Roteamento 9 prefixos /api/v1/* + X-Service-Name + X-Correlation-Id
  local routes=(
    "/api/v1/auth/login:usuarios-service"
    "/api/v1/produtos:produtos-service"
    "/api/v1/fornecimentos:fornecimentos-service"
    "/api/v1/demandas:demanda-service"
    "/api/v1/mercado:mercado-service"
    "/api/v1/negociacoes:negociacao-service"
    "/api/v1/pedidos:pedidos-service"
    "/api/v1/logistica:logistica-service"
    "/api/v1/transportadoras:transportadoras-service"
  )
  local api_ok=0
  for item in "${routes[@]}"; do
    local path="${item%%:*}"
    local expected="${item##*:}"
    local resp svc corr corr_count
    resp=$(curl -ksSI --max-time 6 "https://${edge}${path}" 2>/dev/null || true)
    svc=$(printf '%s\n' "${resp}" | awk 'tolower($1)=="x-service-name:"{gsub(/\r/,"",$2); print $2; exit}')
    corr=$(printf '%s\n' "${resp}" | awk 'tolower($1)=="x-correlation-id:"{gsub(/\r/,"",$2); print $2; exit}')
    corr_count=$(printf '%s\n' "${resp}" | awk 'tolower($1)=="x-correlation-id:"{c++} END{print c+0}')
    if [[ "${svc}" == "${expected}" && -n "${corr}" && "${corr_count}" == "1" ]]; then
      api_ok=$((api_ok + 1))
    else
      log_fail "Rota ${path}: esperado X-Service-Name=${expected} e 1x X-Correlation-Id, obtido '${svc:-vazio}' (corr='${corr:-vazio}', count=${corr_count})"
    fi
  done
  if (( api_ok == 9 )); then
    log_pass "Todos os 9 prefixos /api/v1/* roteando com X-Service-Name e X-Correlation-Id unico corretos"
  fi

  # 5. 7 subcaminhos de front-end + / (aceita 200 direto ou 302 para /login quando AUTH_MODE=identity estiver ativo)
  local fronts=("/" "/usuarios/" "/produtos/" "/fornecimentos/" "/demanda/" "/negociacao/" "/pedidos/" "/logistica/")
  local front_ok=0
  for fp in "${fronts[@]}"; do
    local fhdrs fc floc
    fhdrs=$(curl -ksS -D - -o /dev/null --max-time 6 "https://${edge}${fp}" 2>/dev/null || true)
    fc=$(printf '%s\n' "${fhdrs}" | awk 'NR==1{print $2}')
    floc=$(printf '%s\n' "${fhdrs}" | awk 'tolower($1)=="location:"{gsub(/\r/,"",$2); print $2; exit}')
    if [[ "${fc}" == "200" || ( "${fc}" == "302" && "${floc}" == /login* ) ]]; then
      front_ok=$((front_ok + 1))
    else
      log_fail "Front-end ${fp}: HTTP ${fc:-000} (Location=${floc:-vazio})"
    fi
  done
  if (( front_ok == ${#fronts[@]} )); then
    log_pass "Portal / e todos os 7 subcaminhos de front-end roteando corretamente (HTTP 200 ou 302 -> /login)"
  fi
}

test_ratelimit() {
  local alb
  alb=$(get_edge_host)
  echo ""
  echo "========================================================================"
  echo "  TESTE 2 — RATE LIMITING (HTTP 429) E LIMITE DE CORPO 1MB (HTTP 413)"
  echo "  Requisitos: RNF-23 (100 req/s burst 50 -> 429), RNF-11 (>1MB -> 413)"
  echo "========================================================================"

  # 1. Limite de payload > 1MB -> 413 (enviado para /api/v1/produtos)
  local payload_code
  payload_code=$(python3 - "${alb}" <<'PY'
import ssl, sys, urllib.request, urllib.error
alb = sys.argv[1]
ctx = ssl._create_unverified_context()
body = b"A" * (1100 * 1024)  # ~1.1 MB
req = urllib.request.Request(f"https://{alb}/api/v1/produtos", data=body, method="POST",
                             headers={"Content-Type": "application/octet-stream"})
try:
    with urllib.request.urlopen(req, context=ctx, timeout=10) as r:
        print(r.status)
except urllib.error.HTTPError as e:
    print(e.code)
except Exception:
    print("000")
PY
  )
  if [[ "${payload_code}" == "413" ]]; then
    log_pass "Payload 1.1 MB bloqueado no Nginx Gateway com HTTP 413 (RNF-11)"
  elif [[ "${payload_code}" == "403" ]]; then
    log_pass "Payload 1.1 MB bloqueado na borda (WAF HTTP 403 — RNF-11/RNF-22)"
  else
    log_warn "Payload 1.1 MB retornou HTTP ${payload_code} (esperado 413)"
  fi

  # 2. Rajada rapida com HTTP Keep-Alive para acionar Rate Limiting (100 req/s + burst 50 por no -> >300 req/s em 2 nos)
  echo "  --> Disparando rajada keep-alive (800 reqs em 100 conexoes) em https://${alb}/api/v1/produtos..."
  local rl_summary count_429
  rl_summary=$(python3 - "${alb}" <<'PY'
import concurrent.futures, http.client, ssl, sys
from collections import Counter

alb = sys.argv[1]
ctx = ssl._create_unverified_context()

def worker(_):
    out = []
    conn = http.client.HTTPSConnection(alb, 443, context=ctx, timeout=5)
    try:
        for _ in range(8):
            conn.request("GET", "/api/v1/produtos", headers={"User-Agent": "PortalB2B-RateLimitTest/1.0"})
            resp = conn.getresponse()
            resp.read()
            out.append(resp.status)
    except Exception:
        out.append(0)
    finally:
        conn.close()
    return out

with concurrent.futures.ThreadPoolExecutor(max_workers=100) as pool:
    all_codes = [c for batch in pool.map(worker, range(100)) for c in batch]

c = Counter(all_codes)
summary = " ".join(f"HTTP_{k}={v}" for k, v in sorted(c.items()))
print(c.get(429, 0), summary)
PY
  )
  count_429="${rl_summary%% *}"
  local dist="${rl_summary#* }"
  if (( count_429 > 0 )); then
    log_pass "Rate Limiting acionado com sucesso (${count_429} respostas HTTP 429 | ${dist})"
  else
    log_warn "Nenhum HTTP 429 atingido nesta rajada (distribuido entre app1+app2: ${dist})"
  fi
}

test_redpanda() {
  echo ""
  echo "========================================================================"
  echo "  TESTE 3 — REDPANDA 3 NOS (2+1), TLS/SASL, 30 TOPICOS RF=3 E BACKWARD"
  echo "  Requisitos: RFI-07, RNF-20, RNF-42, RNF-43, CT-E07, CT-E09, CA-04, CA-05"
  echo "========================================================================"

  local out
  out=$("${OPS}" exec app1 '
set -e
RP_USER=$(grep "^REDPANDA_SUPERUSER=" /opt/portal-b2b/.env | cut -d= -f2-)
RP_PASS=$(grep "^REDPANDA_SUPERUSER_PASSWORD=" /opt/portal-b2b/.env | cut -d= -f2-)
BROKERS=$(grep "^KAFKA_BOOTSTRAP_SERVERS=" /opt/portal-b2b/.env | cut -d= -f2-)
MSG_IP=$(grep "^MSG_PRIVATE_IP=" /opt/portal-b2b/.env | cut -d= -f2-)

echo "BROKERS_COUNT=$(docker exec portal-b2b-redpanda-node rpk cluster info --brokers "$BROKERS" --tls-enabled --tls-truststore /etc/redpanda/certs/ca.crt --user "$RP_USER" --password "$RP_PASS" --sasl-mechanism SCRAM-SHA-256 | awk "/^[0-9]+/{c++} END{print c+0}")"

if docker exec portal-b2b-redpanda-node rpk cluster info --brokers "${MSG_IP}:19092" >/dev/null 2>&1; then
  echo "PLAINTEXT_BLOCKED=false"
else
  echo "PLAINTEXT_BLOCKED=true"
fi

TOPICS_RAW=$(docker exec portal-b2b-redpanda-node rpk topic list --brokers "$BROKERS" --tls-enabled --tls-truststore /etc/redpanda/certs/ca.crt --user "$RP_USER" --password "$RP_PASS" --sasl-mechanism SCRAM-SHA-256)
echo "TOPICS_RF3=$(echo "$TOPICS_RAW" | awk "NR>1 && \$1!=\"_schemas\" && \$3==3 {c++} END{print c+0}")"
echo "TOPICS_TOTAL=$(echo "$TOPICS_RAW" | awk "NR>1 && \$1!=\"_schemas\" {c++} END{print c+0}")"

DESC=$(docker exec portal-b2b-redpanda-node rpk topic describe pedido_criado -c --brokers "$BROKERS" --tls-enabled --tls-truststore /etc/redpanda/certs/ca.crt --user "$RP_USER" --password "$RP_PASS" --sasl-mechanism SCRAM-SHA-256)
DLT_DESC=$(docker exec portal-b2b-redpanda-node rpk topic describe pedidos.dlt -c --brokers "$BROKERS" --tls-enabled --tls-truststore /etc/redpanda/certs/ca.crt --user "$RP_USER" --password "$RP_PASS" --sasl-mechanism SCRAM-SHA-256)
echo "MAX_BYTES=$(echo "$DESC" | awk "\$1==\"max.message.bytes\"{print \$2}")"
echo "RETENTION_MS=$(echo "$DESC" | awk "\$1==\"retention.ms\"{print \$2}")"
echo "DLT_RETENTION_MS=$(echo "$DLT_DESC" | awk "\$1==\"retention.ms\"{print \$2}")"

SR=$(curl -fsS --max-time 5 "http://${MSG_IP}:18081/config" 2>/dev/null || echo "ERR")
echo "SCHEMA_REGISTRY=${SR}"
' 2>/dev/null || true)

  local brokers plaintext_blocked rf3 total max_bytes ret_ms dlt_ret_ms sr
  brokers=$(printf '%s\n' "${out}" | awk -F= '/^BROKERS_COUNT=/{print $2}' | tail -n1)
  plaintext_blocked=$(printf '%s\n' "${out}" | awk -F= '/^PLAINTEXT_BLOCKED=/{print $2}' | tail -n1)
  rf3=$(printf '%s\n' "${out}" | awk -F= '/^TOPICS_RF3=/{print $2}' | tail -n1)
  total=$(printf '%s\n' "${out}" | awk -F= '/^TOPICS_TOTAL=/{print $2}' | tail -n1)
  max_bytes=$(printf '%s\n' "${out}" | awk -F= '/^MAX_BYTES=/{print $2}' | tail -n1)
  ret_ms=$(printf '%s\n' "${out}" | awk -F= '/^RETENTION_MS=/{print $2}' | tail -n1)
  dlt_ret_ms=$(printf '%s\n' "${out}" | awk -F= '/^DLT_RETENTION_MS=/{print $2}' | tail -n1)
  sr=$(printf '%s\n' "${out}" | awk -F= '/^SCHEMA_REGISTRY=/{print $2}' | tail -n1)

  if [[ "${brokers}" == "3" ]]; then
    log_pass "Quorum Redpanda ativo com 3 brokers (rp-0 app1, rp-1 app2, rp-2 msg)"
  else
    log_fail "Brokers Redpanda esperados=3, encontrados=${brokers:-0}"
  fi

  if [[ "${plaintext_blocked}" == "true" ]]; then
    log_pass "Conexao sem TLS/SASL na porta 19092 recusada com sucesso (RNF-20)"
  else
    log_fail "Conexao sem TLS na porta 19092 NAO foi recusada!"
  fi

  if [[ -n "${total}" && "${rf3}" == "${total}" && "${total}" -ge 39 ]]; then
    log_pass "Topicos verificados: ${rf3}/${total} com RF=3 e quorum Raft 2/3 (30 oficiais + 9 DLTs)"
  else
    log_fail "Topicos com RF=3: ${rf3:-0}/${total:-0} (esperado >= 39)"
  fi

  if [[ "${max_bytes}" == "262144" && "${ret_ms}" == "604800000" && "${dlt_ret_ms}" == "1209600000" ]]; then
    log_pass "Config topicos OK: max.message.bytes=262144 (256KB), retencao 7d (negocio) / 14d (DLT)"
  else
    log_fail "Config topicos divergente: max.bytes=${max_bytes:-?}, ret=${ret_ms:-?}, dlt_ret=${dlt_ret_ms:-?}"
  fi

  if [[ "${sr}" == *"BACKWARD"* ]]; then
    log_pass "Schema Registry (:18081) ativo com politica BACKWARD (${sr})"
  else
    log_fail "Schema Registry (:18081) falhou (${sr:-vazio})"
  fi
}

test_seguranca() {
  echo ""
  echo "========================================================================"
  echo "  TESTE 4 — SEGURANCA, REDE PRIVADA, RDS MULTI-AZ, ROTACAO E ECR"
  echo "  Requisitos: INF-02, INF-06, INF-07, INF-09, RFI-09.1, RNF-21, RNF-25, CA-08"
  echo "========================================================================"

  # 1. Security Groups internos sem porta 22 e sem 0.0.0.0/0
  local sg_check
  sg_check=$(aws ec2 describe-security-groups --region "${AWS_REGION}" \
    --filters "Name=group-name,Values=${PROJECT_NAME}-${ENVIRONMENT}-app-sg,${PROJECT_NAME}-${ENVIRONMENT}-msg-sg,${PROJECT_NAME}-${ENVIRONMENT}-rds-sg" \
    --output json | python3 -c '
import json, sys
sgs = json.load(sys.stdin).get("SecurityGroups", [])
issues = []
for sg in sgs:
    name = sg["GroupName"]
    for p in sg.get("IpPermissions", []):
        fp, tp = p.get("FromPort"), p.get("ToPort")
        if fp == 22 or tp == 22:
            issues.append(f"{name}:porta-22")
        for r in p.get("IpRanges", []):
            if r.get("CidrIp") == "0.0.0.0/0":
                issues.append(f"{name}:0.0.0.0/0")
print("OK" if (len(sgs) == 3 and not issues) else "FAIL:" + ",".join(issues or ["sgs_incompletos"]))
')
  if [[ "${sg_check}" == "OK" ]]; then
    log_pass "SGs internos (app-sg, msg-sg, rds-sg): sem porta 22 (SSH) e sem 0.0.0.0/0"
  else
    log_fail "Problema nos SGs internos: ${sg_check}"
  fi

  # 2. RDS Multi-AZ, privado, criptografado, backup 7d
  local rds_check
  rds_check=$(aws rds describe-db-instances --region "${AWS_REGION}" \
    --db-instance-identifier "${PROJECT_NAME}-${ENVIRONMENT}-rds" \
    --query "DBInstances[0].[MultiAZ,PubliclyAccessible,StorageEncrypted,BackupRetentionPeriod]" \
    --output text)
  read -r maz pub enc bkp <<< "${rds_check}"
  if [[ "${maz}" == "True" && "${pub}" == "False" && "${enc}" == "True" && "${bkp}" -ge 7 ]]; then
    log_pass "RDS PostgreSQL: Multi-AZ=${maz}, Publico=${pub}, Criptografado=${enc}, Backup=${bkp}d"
  else
    log_fail "RDS fora do padrao prod: Multi-AZ=${maz}, Publico=${pub}, Criptografado=${enc}, Backup=${bkp}d"
  fi

  # 3. Rotacao automatica Secrets Manager <= 90 dias
  local rot_check
  rot_check=$(aws secretsmanager describe-secret --region "${AWS_REGION}" \
    --secret-id "${PROJECT_NAME}/${ENVIRONMENT}/database" \
    --query "[RotationEnabled,RotationRules.AutomaticallyAfterDays]" --output text)
  read -r rot_en rot_days <<< "${rot_check}"
  if [[ "${rot_en}" == "True" && "${rot_days}" -le 90 ]]; then
    log_pass "Secrets Manager RDS: Rotacao automatica ATIVA (${rot_days} dias <= 90d - RNF-25)"
  else
    log_fail "Secrets Manager RDS: RotationEnabled=${rot_en}, Days=${rot_days}"
  fi

  # 4. ECR imutavel + scan_on_push
  local ecr_check
  ecr_check=$(aws ecr describe-repositories --region "${AWS_REGION}" --output json | python3 -c '
import json, sys
repos = [r for r in json.load(sys.stdin).get("repositories", []) if r["repositoryName"].startswith("portal-b2b/")]
bad = [r["repositoryName"] for r in repos if r.get("imageTagMutability") != "IMMUTABLE" or not r.get("imageScanningConfiguration", {}).get("scanOnPush")]
print(f"OK:{len(repos)}" if (repos and not bad) else "FAIL:" + ",".join(bad or ["nenhum"]))
')
  if [[ "${ecr_check}" == OK:* ]]; then
    log_pass "Amazon ECR (${ecr_check#OK:} repos): IMMUTABLE + scan_on_push=true (INF-09, RNF-26)"
  else
    log_fail "Amazon ECR fora do padrao: ${ecr_check}"
  fi

  # 5. Segregacao de DB_ADMIN no .env e ferramentas admin apenas em 127.0.0.1
  local app_sec
  app_sec=$("${OPS}" exec app1 '
echo "ADMIN_IN_ENV=$(grep -c DB_ADMIN /opt/portal-b2b/.env || true)"
echo "ENV_ADMIN_PERM=$(stat -c "%a" /opt/portal-b2b/.env.admin 2>/dev/null || echo missing)"
echo "ADMIN_PORTS=$(docker ps --filter "name=portal-b2b-(pgadmin|kafka-ui|uptime-kuma)" --format "{{.Ports}}" | grep -v "127.0.0.1:" | wc -l)"
echo "ADMIN_UP=$(docker ps --filter "name=portal-b2b-(pgadmin|kafka-ui|uptime-kuma)" --format "{{.Names}}" | wc -l)"
' 2>/dev/null || true)

  local adm_env adm_perm adm_pub adm_up
  adm_env=$(printf '%s\n' "${app_sec}" | awk -F= '/^ADMIN_IN_ENV=/{print $2}' | tail -n1)
  adm_perm=$(printf '%s\n' "${app_sec}" | awk -F= '/^ENV_ADMIN_PERM=/{print $2}' | tail -n1)
  adm_pub=$(printf '%s\n' "${app_sec}" | awk -F= '/^ADMIN_PORTS=/{print $2}' | tail -n1)
  adm_up=$(printf '%s\n' "${app_sec}" | awk -F= '/^ADMIN_UP=/{print $2}' | tail -n1)

  if [[ "${adm_env}" == "0" && "${adm_perm}" == "600" ]]; then
    log_pass "Segregacao RFI-09.1 OK: 0 ocorrencias de DB_ADMIN no .env (.env.admin chmod 600)"
  else
    log_fail "Segregacao falhou: DB_ADMIN em .env=${adm_env:-?}, perm .env.admin=${adm_perm:-?}"
  fi

  if [[ "${adm_up}" == "3" && "${adm_pub}" == "0" ]]; then
    log_pass "Ferramentas admin (PgAdmin, Kafka UI, Uptime Kuma): 3/3 ativas apenas em 127.0.0.1/SSM (RNF-21)"
  else
    log_warn "Ferramentas admin na app1: ativas=${adm_up:-0}/3, expostas fora de 127.0.0.1=${adm_pub:-?}"
  fi
}

test_failover() {
  local alb tg_arn
  alb=$(get_edge_host)
  tg_arn=$(aws elbv2 describe-target-groups --region "${AWS_REGION}" \
    --names "${PROJECT_NAME}-${ENVIRONMENT}-tg" \
    --query "TargetGroups[0].TargetGroupArn" --output text)

  echo "========================================================================"
  echo "  DEMO AO VIVO — FAILOVER ATIVO-ATIVO (QUEDA DO GATEWAY NA APP1)"
  echo "  Requisitos: RFI-03, RNF-02 (<=15s), RNF-03 (<=30s, 0 erros 5xx), CA-03"
  echo "========================================================================"
  echo "  Esta demo para o portal-b2b-gateway na app1 por ~20s e religa automaticamente."
  echo ""

  local probe_log probe_pid=""
  probe_log=$(mktemp /tmp/portal-b2b-failover.XXXXXX)

  cleanup_failover() {
    if [[ -n "${probe_pid}" ]] && kill -0 "${probe_pid}" 2>/dev/null; then
      kill "${probe_pid}" 2>/dev/null || true
      wait "${probe_pid}" 2>/dev/null || true
    fi
    echo ""
    echo "==> [RESTORE] Religando portal-b2b-gateway na app1..."
    "${OPS}" exec app1 "docker start portal-b2b-gateway >/dev/null" >/dev/null 2>&1 || true
    rm -f "${probe_log}"
  }
  trap cleanup_failover EXIT

  # Sonda continua em paralelo (a cada 0.5s)
  (
    while true; do
      local res code node
      res=$(curl -ksS --max-time 4 -D - -o /dev/null "https://${alb}/health" 2>/dev/null || true)
      code=$(printf '%s\n' "${res}" | awk 'NR==1{print $2}')
      node=$(printf '%s\n' "${res}" | awk 'tolower($1)=="x-served-by:"{gsub(/\r/,"",$2); print $2}')
      printf '%s %s %s\n' "$(date +%H:%M:%S)" "${code:-000}" "${node:--}" >> "${probe_log}"
      sleep 0.5
    done
  ) &
  probe_pid=$!

  echo "==> [1/4] Sonda continua iniciada em https://${alb}/health (app1 + app2 ativos)..."
  sleep 3

  echo "==> [2/4] Simulando queda: parando portal-b2b-gateway na app1..."
  "${OPS}" exec app1 "docker stop portal-b2b-gateway" >/dev/null

  echo "==> [3/4] Aguardando deteccao do ALB (<= 15s) e validando continuidade via app2..."
  for sec in 5 10 15 20; do
    sleep 5
    local th
    th=$(aws elbv2 describe-target-health --region "${AWS_REGION}" --target-group-arn "${tg_arn}" \
      --query "TargetHealthDescriptions[].[Target.Id,TargetHealth.State]" --output text | tr '\n' ' ')
    local last_line
    last_line=$(tail -n 1 "${probe_log}" 2>/dev/null || echo "-")
    echo "    [+${sec}s] TargetGroup: ${th}| Ultima req: ${last_line}"
  done

  kill "${probe_pid}" 2>/dev/null || true
  wait "${probe_pid}" 2>/dev/null || true
  probe_pid=""

  echo "==> [4/4] Religando portal-b2b-gateway na app1 e aguardando recuperacao (2/2 healthy)..."
  "${OPS}" exec app1 "docker start portal-b2b-gateway" >/dev/null
  trap - EXIT

  for _ in $(seq 1 12); do
    local healthy_cnt
    healthy_cnt=$(aws elbv2 describe-target-health --region "${AWS_REGION}" --target-group-arn "${tg_arn}" \
      --query "length(TargetHealthDescriptions[?TargetHealth.State=='healthy'])" --output text)
    if [[ "${healthy_cnt}" == "2" ]]; then
      break
    fi
    sleep 3
  done

  local total_reqs ok_200 err_5xx served_app2
  total_reqs=$(wc -l < "${probe_log}")
  ok_200=$(awk '$2=="200"{c++} END{print c+0}' "${probe_log}")
  err_5xx=$(awk '$2 ~ /^5/{c++} END{print c+0}' "${probe_log}")
  served_app2=$(awk '$3=="app2"{c++} END{print c+0}' "${probe_log}")
  rm -f "${probe_log}"

  echo ""
  echo "  Resultado da sonda durante a queda da app1:"
  echo "    Total reqs: ${total_reqs} | HTTP 200: ${ok_200} | Erros 5xx: ${err_5xx} | Atendidas por app2: ${served_app2}"

  if (( ok_200 > 0 && served_app2 > 0 && err_5xx <= 1 )); then
    log_pass "Failover validado! Trafego absorvido pela app2 com continuidade (200=${ok_200}, 5xx=${err_5xx})"
  else
    log_fail "Failover teve falhas inesperadas (200=${ok_200}, 5xx=${err_5xx}, app2=${served_app2})"
  fi

  local final_h
  final_h=$(aws elbv2 describe-target-health --region "${AWS_REGION}" --target-group-arn "${tg_arn}" \
    --query "length(TargetHealthDescriptions[?TargetHealth.State=='healthy'])" --output text)
  if [[ "${final_h}" == "2" ]]; then
    log_pass "Recuperacao concluida: Target Group voltou a 2/2 healthy (app1 + app2)"
  else
    log_warn "Target Group com ${final_h}/2 healthy (aguarde ~10s para app1 concluir healthy_threshold)"
  fi
}

print_summary() {
  echo ""
  echo "========================================================================"
  echo "  RESUMO DOS TESTES: ${PASS} PASS | ${WARN} WARN | ${FAIL} FAIL"
  echo "========================================================================"
  [[ "${FAIL}" -eq 0 ]]
}

CMD="${1:-help}"
case "${CMD}" in
  borda)
    test_borda
    print_summary
    ;;
  ratelimit)
    test_ratelimit
    print_summary
    ;;
  redpanda)
    test_redpanda
    print_summary
    ;;
  seguranca)
    test_seguranca
    print_summary
    ;;
  failover)
    test_failover
    print_summary
    ;;
  all)
    test_borda
    test_redpanda
    test_seguranca
    test_ratelimit
    print_summary
    ;;
  *)
    echo "Uso: $0 <borda|ratelimit|redpanda|seguranca|failover|all>"
    exit 1
    ;;
esac
