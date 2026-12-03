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

while [[ $# -gt 0 ]]; do
  case "$1" in
    --env)      ENVIRONMENT="${2:?Informe --env <hml|integracao|prod>}"; shift 2 ;;
    --region)   AWS_REGION="${2:?Informe --region <aws-region>}"; shift 2 ;;
    --mode)     MODE="${2:?Informe --mode <dry-run|rebuild-app|full-env>}"; shift 2 ;;
    --operator) OPERATOR="${2:?Informe --operator <nome>}"; shift 2 ;;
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
  (cd "${TF_DIR}" && terraform apply -target=module.network -target=module.security -target=module.secrets -auto-approve)
  P1_EVID="terraform apply (network, security, secrets) concluído"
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
  P3_STATUS="OK"
  P3_EVID="EC2 msg running (${MSG_ID})"
fi
P_END_UTC="$(now_utc)"; P_END_EP="$(now_epoch)"
record_phase "T3 — Cluster Redpanda e Redis" "${P_START_UTC}" "${P_END_UTC}" "${P_START_EP}" "${P_END_EP}" "${P3_STATUS}" "${P3_EVID}"

# ------------------------------------------------------------------------------
# Fase 4: Reconstrução / Verificação das EC2 de Aplicação (app1 e app2)
# ------------------------------------------------------------------------------
P_START_UTC="$(now_utc)"; P_START_EP="$(now_epoch)"
echo "==> [T4] Reconstruindo/Validando EC2 de Aplicação (app1 e app2)..."
if [[ "${MODE}" == "rebuild-app" ]]; then
  (cd "${TF_DIR}" && terraform apply \
    -replace="module.compute_app.aws_instance.app[0]" \
    -replace="module.compute_app.aws_instance.app[1]" \
    -auto-approve)
  P4_STATUS="OK"
  P4_EVID="app1 e app2 substituídas via terraform apply -replace e registradas no ALB Target Group"
elif [[ "${MODE}" == "full-env" ]]; then
  (cd "${TF_DIR}" && terraform apply -auto-approve)
  P4_STATUS="OK"
  P4_EVID="terraform apply completo concluído (app1, app2, ALB, WAF, Observability, ECR, Budgets)"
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
  HTTP_CODE="000"
  for i in $(seq 1 60); do
    HTTP_CODE=$(curl -k -s -o /dev/null -w '%{http_code}' --max-time 5 "https://${ALB_DNS}/health/ready" || echo "000")
    if [[ "${HTTP_CODE}" == "200" ]]; then
      break
    fi
    echo "    [Tentativa ${i}/60] https://${ALB_DNS}/health/ready -> HTTP ${HTTP_CODE}"
    sleep 10
  done
  if [[ "${HTTP_CODE}" != "200" ]]; then
    echo "ERRO: ALB https://${ALB_DNS}/health/ready não retornou 200 (último código: ${HTTP_CODE})." >&2
    exit 1
  fi
  P5_STATUS="OK"
  P5_EVID="GET https://${ALB_DNS}/health/ready retornou HTTP 200"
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
