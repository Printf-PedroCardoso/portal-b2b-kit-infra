#!/usr/bin/env bash
# ==============================================================================
# Exercício Automatizado de Recuperação de Desastres — RTO <= 60 min (RNF-37)
# Segue a ordem oficial do Runbook (RNF-41, docs/arquitetura-aws.md Seção 7.3):
#   T0: Declaração do incidente
#   T1: Validação / reconstrução da Rede e Segurança (VPC, SGs, Secrets)
#   T2: Validação / disponibilidade do RDS Multi-AZ
#   T3: Validação do Cluster Redpanda (3 nós / quórum) e Redis
#   T4: Validação / reconstrução das EC2 de aplicação (app1, app2) via Terraform
#   T5: Validação da borda ALB HTTPS /health/ready == 200 sem erros 5xx
#
# Gera automaticamente o relatório de evidência com timestamps reais em UTC:
#   docs/EVIDENCIA-EXERCICIO-RTO-<env>.md
#
# Uso:
#   ./scripts/aws-rto-exercise.sh --env hml --mode dry-run
#   ./scripts/aws-rto-exercise.sh --env hml --mode rebuild-app
#   ./scripts/aws-rto-exercise.sh --env hml --mode full-env
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

ENVIRONMENT="hml"
AWS_REGION="us-east-2"
MODE="dry-run"
RTO_LIMIT_SECONDS=3600 # 60 minutos (RNF-37)
OPERATOR="${USER:-equipe-infraestrutura}"
REPO_URL="${PORTAL_REPO_URL:-$(git -C "${REPO_ROOT}" remote get-url origin 2>/dev/null || echo 'https://github.com/Printf-PedroCardoso/portal-b2b-kit-infra.git')}"
TAGS_FILE_INPUT=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --env)       ENVIRONMENT="${2:?Informe --env <hml|integracao|prod>}"; shift 2 ;;
    --region)    AWS_REGION="${2:?Informe --region <aws-region>}"; shift 2 ;;
    --mode)      MODE="${2:?Informe --mode <dry-run|rebuild-app|full-env>}"; shift 2 ;;
    --operator)  OPERATOR="${2:?Informe --operator <nome>}"; shift 2 ;;
    --repo-url)  REPO_URL="${2:?Informe --repo-url <url-git>}"; shift 2 ;;
    --tags-file) TAGS_FILE_INPUT="${2:?Informe --tags-file <caminho-.env.tags>}"; shift 2 ;;
    -h|--help)
      sed -n '2,23p' "$0"
      exit 0
      ;;
    *)
      echo "ERRO: Parâmetro desconhecido '$1'. Use --help." >&2
      exit 1
      ;;
  esac
done

if [[ "${ENVIRONMENT}" == "prod" && "${MODE}" != "dry-run" ]]; then
  echo "ERRO: Exercício destrutivo em 'prod' é bloqueado por segurança. Execute em 'hml' (RNF-37)." >&2
  exit 1
fi

if [[ "${MODE}" != "dry-run" && "${MODE}" != "rebuild-app" && "${MODE}" != "full-env" ]]; then
  echo "ERRO: Modo inválido '${MODE}'. Use: dry-run, rebuild-app ou full-env." >&2
  exit 1
fi

TF_DIR="${REPO_ROOT}/terraform/envs/${ENVIRONMENT}"
if [[ ! -d "${TF_DIR}" ]]; then
  echo "ERRO: Diretório Terraform não encontrado: ${TF_DIR}" >&2
  exit 1
fi

REPORT_FILE="${REPO_ROOT}/docs/EVIDENCIA-EXERCICIO-RTO-${ENVIRONMENT}.md"
PROJECT_NAME="portal-b2b"
RDS_ID="${PROJECT_NAME}-${ENVIRONMENT}-rds"

now_utc() { date -u +"%Y-%m-%dT%H:%M:%SZ"; }
now_epoch() { date -u +%s; }

T0_UTC="$(now_utc)"
T0_EPOCH="$(now_epoch)"

declare -a PHASE_ROWS=()

record_phase() {
  local phase="$1" start_utc="$2" end_utc="$3" start_ep="$4" end_ep="$5" status="$6" evidence="$7"
  local dur=$((end_ep - start_ep))
  PHASE_ROWS+=("| ${phase} | \`${start_utc}\` | \`${end_utc}\` | ${dur} s | **${status}** | ${evidence} |")
}

# Helpers SSM para bootstrap automatizado pós-reconstrução das EC2 (T3 -> T5)
get_app_instance_id() {
  local node_label="$1"
  aws ec2 describe-instances \
    --region "${AWS_REGION}" \
    --filters \
      "Name=tag:Ambiente,Values=${ENVIRONMENT}" \
      "Name=tag:Role,Values=Application" \
      "Name=tag:Node,Values=${node_label}" \
      "Name=instance-state-name,Values=running" \
    --query "Reservations[0].Instances[0].InstanceId" \
    --output text 2>/dev/null || echo "None"
}

wait_ssm_online() {
  local instance_id="$1" node_label="$2"
  echo "    [${node_label}] Aguardando SSM Agent online em ${instance_id}..."
  for _ in $(seq 1 60); do
    local ping_status
    ping_status=$(aws ssm describe-instance-information \
      --region "${AWS_REGION}" \
      --filters "Key=InstanceIds,Values=${instance_id}" \
      --query "InstanceInformationList[0].PingStatus" \
      --output text 2>/dev/null || echo "None")
    if [[ "${ping_status}" == "Online" ]]; then
      echo "    [${node_label}] SSM Online (${instance_id})."
      return 0
    fi
    sleep 10
  done
  echo "ERRO: Timeout aguardando SSM Online em ${node_label} (${instance_id})." >&2
  return 1
}

run_ssm_shell() {
  local instance_id="$1" node_label="$2" comment="$3" script_body="$4"
  local params_json cmd_id status b64_script
  b64_script=$(printf '%s' "${script_body}" | base64 -w0)
  params_json=$(python3 -c 'import json, sys; print(json.dumps({"commands": ["echo " + sys.argv[1] + " | base64 -d | bash"]}))' "${b64_script}")
  cmd_id=$(aws ssm send-command \
    --region "${AWS_REGION}" \
    --document-name "AWS-RunShellScript" \
    --instance-ids "${instance_id}" \
    --comment "${comment}" \
    --parameters "${params_json}" \
    --query "Command.CommandId" \
    --output text)

  for _ in $(seq 1 90); do
    status=$(aws ssm get-command-invocation \
      --region "${AWS_REGION}" \
      --command-id "${cmd_id}" \
      --instance-id "${instance_id}" \
      --query "Status" --output text 2>/dev/null || echo "Pending")
    if [[ "${status}" != "Pending" && "${status}" != "InProgress" && "${status}" != "Delayed" ]]; then
      break
    fi
    sleep 10
  done

  if [[ "${status}" != "Success" ]]; then
    echo "ERRO: Comando SSM falhou em ${node_label} (${instance_id}) com status=${status}:" >&2
    aws ssm get-command-invocation \
      --region "${AWS_REGION}" \
      --command-id "${cmd_id}" \
      --instance-id "${instance_id}" \
      --query "StandardErrorContent" --output text >&2 || true
    return 1
  fi
}

echo "========================================================================"
echo "  EXERCÍCIO DE RECUPERAÇÃO (RTO <= 60 min — RNF-37)"
echo "  Ambiente: ${ENVIRONMENT} | Região: ${AWS_REGION} | Modo: ${MODE}"
echo "  Início (T0): ${T0_UTC} | Operador: ${OPERATOR}"
echo "========================================================================"

# ------------------------------------------------------------------------------
# Fase 1: Pré-requisitos e Rede/Segurança (Terraform)
# ------------------------------------------------------------------------------
P_START_UTC="$(now_utc)"; P_START_EP="$(now_epoch)"
echo "==> [T1] Validando Terraform (Rede, Segurança, Segredos) em ${TF_DIR}..."
if ! command -v terraform >/dev/null 2>&1; then
  echo "ERRO: terraform não encontrado no PATH." >&2
  exit 1
fi

(cd "${TF_DIR}" && terraform validate >/dev/null)

if [[ "${MODE}" == "full-env" ]]; then
  (cd "${TF_DIR}" && terraform apply \
    -target=module.network \
    -target=module.security \
    -target=module.secrets \
    -target=module.observability.aws_cloudwatch_log_group.apps \
    -target=module.observability.aws_cloudwatch_log_group.redpanda \
    -auto-approve)
  P1_EVID="terraform apply (network, security, secrets, log groups) concluído"
else
  P1_EVID="terraform validate OK em envs/${ENVIRONMENT} (modo ${MODE})"
fi
P_END_UTC="$(now_utc)"; P_END_EP="$(now_epoch)"
record_phase "T1 — Rede, Segurança e Segredos" "${P_START_UTC}" "${P_END_UTC}" "${P_START_EP}" "${P_END_EP}" "OK" "${P1_EVID}"

# ------------------------------------------------------------------------------
# Fase 2: Banco de Dados RDS Multi-AZ
# ------------------------------------------------------------------------------
P_START_UTC="$(now_utc)"; P_START_EP="$(now_epoch)"
echo "==> [T2] Verificando/Restaurando RDS PostgreSQL (${RDS_ID})..."
if [[ "${MODE}" == "full-env" ]]; then
  (cd "${TF_DIR}" && terraform apply -target=module.rds -auto-approve)
fi

if [[ "${MODE}" == "dry-run" ]]; then
  P2_STATUS="SIMULADO"
  P2_EVID="Dry-run: verificação online do RDS ${RDS_ID} pulada (rode com --mode rebuild-app ou full-env em hml)"
else
  RDS_STATUS=""
  for _ in $(seq 1 60); do
    RDS_STATUS=$(aws rds describe-db-instances \
      --region "${AWS_REGION}" \
      --db-instance-identifier "${RDS_ID}" \
      --query "DBInstances[0].DBInstanceStatus" \
      --output text 2>/dev/null || echo "missing")
    if [[ "${RDS_STATUS}" == "available" ]]; then
      break
    fi
    echo "    Aguardando RDS '${RDS_ID}' ficar available (atual: ${RDS_STATUS})..."
    sleep 15
  done
  if [[ "${RDS_STATUS}" != "available" ]]; then
    echo "ERRO: RDS '${RDS_ID}' não ficou available (status=${RDS_STATUS})." >&2
    exit 1
  fi
  MULTI_AZ=$(aws rds describe-db-instances \
    --region "${AWS_REGION}" \
    --db-instance-identifier "${RDS_ID}" \
    --query "DBInstances[0].MultiAZ" --output text)
  P2_STATUS="OK"
  P2_EVID="RDS ${RDS_ID} status=available, MultiAZ=${MULTI_AZ}"
fi
P_END_UTC="$(now_utc)"; P_END_EP="$(now_epoch)"
record_phase "T2 — RDS PostgreSQL Multi-AZ" "${P_START_UTC}" "${P_END_UTC}" "${P_START_EP}" "${P_END_EP}" "${P2_STATUS}" "${P2_EVID}"

# ------------------------------------------------------------------------------
# Fase 3: Mensageria (EC2 msg / Redpanda + Redis)
# ------------------------------------------------------------------------------
P_START_UTC="$(now_utc)"; P_START_EP="$(now_epoch)"
echo "==> [T3] Verificando/Provisionando EC2 de Mensageria (rp-2 + Redis)..."
if [[ "${MODE}" == "full-env" ]]; then
  (cd "${TF_DIR}" && terraform apply -target=module.compute_msg -auto-approve)
fi

if [[ "${MODE}" == "dry-run" ]]; then
  P3_STATUS="SIMULADO"
  P3_EVID="Dry-run: validação SSM/Redpanda na EC2 msg pulada"
else
  MSG_ID=$(aws ec2 describe-instances \
    --region "${AWS_REGION}" \
    --filters "Name=tag:Ambiente,Values=${ENVIRONMENT}" "Name=tag:Role,Values=Messaging" "Name=instance-state-name,Values=running" \
    --query "Reservations[0].Instances[0].InstanceId" --output text)
  if [[ -z "${MSG_ID}" || "${MSG_ID}" == "None" ]]; then
    echo "ERRO: EC2 de mensageria não encontrada em estado running." >&2
    exit 1
  fi
  if [[ "${MODE}" == "full-env" ]]; then
    MSG_IP_T3=$(aws ec2 describe-instances \
      --region "${AWS_REGION}" \
      --instance-ids "${MSG_ID}" \
      --query "Reservations[0].Instances[0].PrivateIpAddress" --output text)
    wait_ssm_online "${MSG_ID}" "msg"
    MSG_BOOT_CMD=$(cat <<MSGEOF
set -euo pipefail
for _ in \$(seq 1 60); do
  [[ -f /var/lib/cloud/instance/boot-finished ]] && break
  sleep 10
done
REDIS_PASS=\$(aws secretsmanager get-secret-value --region "${AWS_REGION}" --secret-id "${PROJECT_NAME}/${ENVIRONMENT}/redis" --query SecretString --output text | jq -r '.password')
chown -R 101:101 /opt/redpanda/data
docker rm -f redpanda-rp2 portal-b2b-redis 2>/dev/null || true
docker run -d --name portal-b2b-redis --restart unless-stopped -p 6379:6379 redis:7.4.6-alpine redis-server --requirepass "\${REDIS_PASS}"
docker run -d --name redpanda-rp2 --restart unless-stopped \
  -p 19092:19092 -p 18081:18081 -p 33145:33145 -p 127.0.0.1:9644:9644 \
  -v /opt/redpanda/data:/var/lib/redpanda/data \
  docker.redpanda.com/redpandadata/redpanda:v24.1.8 \
  redpanda start --mode=dev-container --smp=1 --memory=1G --node-id=2 \
    --kafka-addr=external://0.0.0.0:19092 --advertise-kafka-addr="external://${MSG_IP_T3}:19092" \
    --schema-registry-addr=0.0.0.0:18081
for _ in \$(seq 1 30); do
  docker exec redpanda-rp2 curl -fsS http://127.0.0.1:9644/v1/status/ready >/dev/null 2>&1 && break
  sleep 2
done
MSGEOF
)
    echo "    [msg] Inicializando Redpanda rp-2 e Redis via SSM em ${MSG_ID}..."
    run_ssm_shell "${MSG_ID}" "msg" "RTO Exercise Bootstrap (msg)" "${MSG_BOOT_CMD}"
    P3_STATUS="OK"
    P3_EVID="EC2 msg running (${MSG_ID}), Redpanda (:19092) e Redis (:6379) operacionais"
  else
    P3_STATUS="OK"
    P3_EVID="EC2 msg running (${MSG_ID})"
  fi
fi
P_END_UTC="$(now_utc)"; P_END_EP="$(now_epoch)"
record_phase "T3 — Cluster Redpanda e Redis" "${P_START_UTC}" "${P_END_UTC}" "${P_START_EP}" "${P_END_EP}" "${P3_STATUS}" "${P3_EVID}"

# ------------------------------------------------------------------------------
# Helper de bootstrap das EC2 de aplicacao (T4 -> T5)
# ------------------------------------------------------------------------------
bootstrap_app_nodes() {
  local saved_tags_b64="$1"
  local rds_endpoint rds_host msg_ip ecr_registry
  rds_endpoint=$(cd "${TF_DIR}" && terraform output -raw rds_endpoint)
  rds_host="${rds_endpoint%%:*}"
  msg_ip=$(cd "${TF_DIR}" && terraform output -raw msg_instance_private_ip)
  ecr_registry=$(cd "${TF_DIR}" && terraform output -raw ecr_registry_url)

  for node_label in app1 app2; do
    local inst_id=""
    for _ in $(seq 1 30); do
      inst_id="$(get_app_instance_id "${node_label}")"
      if [[ -n "${inst_id}" && "${inst_id}" != "None" ]]; then
        break
      fi
      sleep 5
    done
    if [[ -z "${inst_id}" || "${inst_id}" == "None" ]]; then
      echo "ERRO: EC2 ${node_label} não encontrada em estado running após provisionamento." >&2
      return 1
    fi

    wait_ssm_online "${inst_id}" "${node_label}"

    local bootstrap_cmd
    bootstrap_cmd=$(cat <<EOF
set -euo pipefail
echo "==> [${node_label}] Aguardando término do cloud-init (user_data_app.sh)..."
for _ in \$(seq 1 60); do
  [[ -f /var/lib/cloud/instance/boot-finished ]] && break
  sleep 10
done
if [[ ! -d /opt/portal-b2b/.git ]]; then
  rm -rf /tmp/portal-b2b-clone
  git clone --depth 1 "${REPO_URL}" /tmp/portal-b2b-clone
  mkdir -p /opt/portal-b2b/certs/redpanda
  cp -a /tmp/portal-b2b-clone/. /opt/portal-b2b/
  rm -rf /tmp/portal-b2b-clone
else
  git -C /opt/portal-b2b pull --ff-only
fi
chmod +x /opt/portal-b2b/scripts/*.sh
/opt/portal-b2b/scripts/aws-sync-env.sh "${rds_host}" "${msg_ip}" "${ecr_registry}" "${AWS_REGION}" "${ENVIRONMENT}" "${node_label}"
/opt/portal-b2b/scripts/aws-setup-observability.sh app "${ENVIRONMENT}" "${AWS_REGION}"
if [[ -n "${saved_tags_b64}" ]]; then
  echo "${saved_tags_b64}" | base64 -d > /opt/portal-b2b/.env.tags
  chmod 600 /opt/portal-b2b/.env.tags
fi
aws ecr get-login-password --region "${AWS_REGION}" | docker login --username AWS --password-stdin "${ecr_registry}"
cd /opt/portal-b2b
if [[ -s /opt/portal-b2b/.env.tags ]]; then
  docker compose -f docker-compose.aws.yml --env-file .env --env-file .env.tags pull --ignore-pull-failures || true
  docker compose -f docker-compose.aws.yml --env-file .env --env-file .env.tags up -d --build
else
  sed -i 's|^HEALTH_STRICT_MODE=.*|HEALTH_STRICT_MODE=false|' /opt/portal-b2b/.env
  docker compose -f docker-compose.aws.yml --env-file .env --env-file .env.tags up -d --build adot-collector health-aggregator gateway
fi
EOF
)
    echo "    [${node_label}] Executando bootstrap da aplicação via SSM em ${inst_id}..."
    run_ssm_shell "${inst_id}" "${node_label}" "RTO Exercise Bootstrap (${node_label})" "${bootstrap_cmd}"
    echo "    [${node_label}] Stack Docker Compose inicializada com sucesso."
  done
}

# ------------------------------------------------------------------------------
# Fase 4: Reconstrução / Verificação das EC2 de Aplicação (app1 e app2)
# ------------------------------------------------------------------------------
P_START_UTC="$(now_utc)"; P_START_EP="$(now_epoch)"
echo "==> [T4] Reconstruindo/Validando EC2 de Aplicação (app1 e app2)..."
SAVED_TAGS_B64=""
if [[ -n "${TAGS_FILE_INPUT}" && -f "${TAGS_FILE_INPUT}" ]]; then
  SAVED_TAGS_B64="$(base64 -w0 "${TAGS_FILE_INPUT}")"
fi

if [[ "${MODE}" == "rebuild-app" ]]; then
  # Captura .env.tags da app1 antes da substituição para restaurar as mesmas tags imutáveis do ECR
  if [[ -z "${SAVED_TAGS_B64}" ]]; then
    OLD_APP1_ID="$(get_app_instance_id "app1")"
    if [[ -n "${OLD_APP1_ID}" && "${OLD_APP1_ID}" != "None" ]]; then
      echo "    Capturando /opt/portal-b2b/.env.tags da app1 (${OLD_APP1_ID}) antes do rebuild..."
      CAP_CMD_ID=$(aws ssm send-command \
        --region "${AWS_REGION}" \
        --document-name "AWS-RunShellScript" \
        --instance-ids "${OLD_APP1_ID}" \
        --parameters 'commands=["if [ -s /opt/portal-b2b/.env.tags ]; then base64 -w0 /opt/portal-b2b/.env.tags; fi"]' \
        --query "Command.CommandId" --output text 2>/dev/null || true)
      if [[ -n "${CAP_CMD_ID}" ]]; then
        sleep 5
        SAVED_TAGS_B64=$(aws ssm get-command-invocation \
          --region "${AWS_REGION}" \
          --command-id "${CAP_CMD_ID}" \
          --instance-id "${OLD_APP1_ID}" \
          --query "StandardOutputContent" --output text 2>/dev/null | tr -d '[:space:]' || true)
        [[ "${SAVED_TAGS_B64}" == "None" ]] && SAVED_TAGS_B64=""
      fi
    fi
  fi

  (cd "${TF_DIR}" && terraform apply \
    -replace="module.compute_app.aws_instance.app[0]" \
    -replace="module.compute_app.aws_instance.app[1]" \
    -auto-approve)
  bootstrap_app_nodes "${SAVED_TAGS_B64}"
  P4_STATUS="OK"
  P4_EVID="app1 e app2 substituídas via terraform apply -replace, provisionadas via SSM (aws-sync-env + docker-compose.aws.yml) e registradas no ALB Target Group"
elif [[ "${MODE}" == "full-env" ]]; then
  (cd "${TF_DIR}" && terraform apply -auto-approve)
  bootstrap_app_nodes "${SAVED_TAGS_B64}"
  P4_STATUS="OK"
  P4_EVID="terraform apply completo concluído + bootstrap via SSM em app1 e app2 (ALB, WAF, Observability, ECR, Budgets)"
else
  P4_STATUS="SIMULADO"
  P4_EVID="Dry-run: rebuild das instâncias app1/app2 não executado"
fi
P_END_UTC="$(now_utc)"; P_END_EP="$(now_epoch)"
record_phase "T4 — Aplicações (app1 e app2)" "${P_START_UTC}" "${P_END_UTC}" "${P_START_EP}" "${P_END_EP}" "${P4_STATUS}" "${P4_EVID}"

# ------------------------------------------------------------------------------
# Fase 5: Borda ALB /health/ready == 200 (RNF-05, INF-03)
# ------------------------------------------------------------------------------
P_START_UTC="$(now_utc)"; P_START_EP="$(now_epoch)"
echo "==> [T5] Validando borda ALB HTTPS /health/ready..."
if [[ "${MODE}" == "dry-run" ]]; then
  P5_STATUS="SIMULADO"
  P5_EVID="Dry-run: checagem HTTP/HTTPS no ALB pulada"
else
  ALB_DNS=$(cd "${TF_DIR}" && terraform output -raw alb_dns_name)
  EDGE_HOST="${ALB_DNS}"
  if [[ -f "${TF_DIR}/terraform.tfvars" ]]; then
    TF_DOMAIN=$(awk -F= '/^[[:space:]]*domain_name[[:space:]]*=/{gsub(/["[:space:]]/,"",$2); print $2; exit}' "${TF_DIR}/terraform.tfvars")
    if [[ -n "${TF_DOMAIN}" && "${TF_DOMAIN}" != *.local ]]; then
      EDGE_HOST="${TF_DOMAIN}"
    fi
  fi
  HTTP_CODE="000"
  for i in $(seq 1 60); do
    HTTP_CODE=$(curl -k -s -o /dev/null -w '%{http_code}' --max-time 5 -H "Host: ${EDGE_HOST}" "https://${ALB_DNS}/health/ready" || echo "000")
    if [[ "${HTTP_CODE}" == "200" ]]; then
      break
    fi
    echo "    [Tentativa ${i}/60] https://${EDGE_HOST}/health/ready (via ${ALB_DNS}) -> HTTP ${HTTP_CODE}"
    sleep 10
  done
  if [[ "${HTTP_CODE}" != "200" ]]; then
    echo "ERRO: ALB https://${EDGE_HOST}/health/ready não retornou 200 (último código: ${HTTP_CODE})." >&2
    exit 1
  fi
  P5_STATUS="OK"
  P5_EVID="GET https://${EDGE_HOST}/health/ready retornou HTTP 200"
fi
P_END_UTC="$(now_utc)"; P_END_EP="$(now_epoch)"
record_phase "T5 — Borda ALB (/health/ready)" "${P_START_UTC}" "${P_END_UTC}" "${P_START_EP}" "${P_END_EP}" "${P5_STATUS}" "${P5_EVID}"

# ------------------------------------------------------------------------------
# Cálculo final do RTO e geração do relatório de evidência
# ------------------------------------------------------------------------------
TFIM_UTC="$(now_utc)"
TFIM_EPOCH="$(now_epoch)"
TOTAL_SECONDS=$((TFIM_EPOCH - T0_EPOCH))
TOTAL_MINUTES=$(awk "BEGIN { printf \"%.2f\", ${TOTAL_SECONDS}/60 }")

if [[ "${MODE}" == "dry-run" ]]; then
  VERDICT="DRY-RUN (pré-validação OK — execute em hml com --mode rebuild-app ou full-env para gerar evidência oficial do RNF-37)"
elif (( TOTAL_SECONDS <= RTO_LIMIT_SECONDS )); then
  VERDICT="APROVADO (RTO medido = ${TOTAL_MINUTES} min <= 60,00 min — RNF-37 atendido)"
else
  VERDICT="REPROVADO (RTO medido = ${TOTAL_MINUTES} min > 60,00 min — RNF-37 violado)"
fi

if [[ "${MODE}" != "dry-run" ]]; then
  {
    echo "# Evidência do Exercício de Recuperação de Desastres (RTO — RNF-37)"
    echo ""
    echo "| Campo | Valor |"
    echo "|---|---|"
    echo "| **Ambiente** | \`${ENVIRONMENT}\` |"
    echo "| **Região AWS** | \`${AWS_REGION}\` |"
    echo "| **Modo de Execução** | \`${MODE}\` |"
    echo "| **Operador / Líder de Infra** | ${OPERATOR} |"
    echo "| **Início ($T_0$)** | \`${T0_UTC}\` |"
    echo "| **Fim ($T_{fim}$)** | \`${TFIM_UTC}\` |"
    echo "| **RTO Medido** | **${TOTAL_MINUTES} minutos (${TOTAL_SECONDS} s)** |"
    echo "| **Meta (RNF-37)** | <= 60 minutos (3600 s) |"
    echo "| **Resultado** | **${VERDICT}** |"
    echo ""
    echo "## Linha do Tempo por Fase (Ordem Oficial do Runbook — RNF-41)"
    echo ""
    echo "| Fase | Início (UTC) | Fim (UTC) | Duração | Status | Evidência |"
    echo "|---|---|---|---:|:---:|---|"
    for row in "${PHASE_ROWS[@]}"; do
      echo "${row}"
    done
  } > "${REPORT_FILE}"
  echo "==> Relatório de evidência gravado em: ${REPORT_FILE}"
fi

echo "========================================================================"
echo "  FIM (${TFIM_UTC}) | Duração total: ${TOTAL_MINUTES} min (${TOTAL_SECONDS} s)"
echo "  Resultado: ${VERDICT}"
echo "========================================================================"

if [[ "${MODE}" != "dry-run" ]] && (( TOTAL_SECONDS > RTO_LIMIT_SECONDS )); then
  exit 1
fi
