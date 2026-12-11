#!/usr/bin/env bash
# ==============================================================================
# CLI rapido de operacao AWS (Portal B2B - Ambiente de Integracao)
#
# Permite conectar via SSM, ver status da infra, listar containers, puxar logs
# de app1/app2/msg/CloudWatch e rodar comandos/migrations com 1 linha.
#
# Pre-requisitos locais:
#   - aws-cli v2 configurado (aws configure ou AWS_PROFILE)
#   - session-manager-plugin (apenas para o subcomando `ssh`)
#
# Variaveis opcionais:
#   AWS_REGION=us-east-2   ENVIRONMENT=integracao   PROJECT_NAME=portal-b2b
# ==============================================================================

set -euo pipefail

AWS_REGION="${AWS_REGION:-us-east-2}"
ENVIRONMENT="${ENVIRONMENT:-integracao}"
PROJECT_NAME="${PROJECT_NAME:-portal-b2b}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

GH_ALL_REPOS=(
  "Printf-PedroCardoso/portal-b2b-kit-infra"
  "zzMaverick/BDSD"
  "HugoParzival007/portal-b2b-UI-UX"
  "Matheus-Allvz/Identity-Service"
  "davicalvarenga/Sistema-MicServ-SD"
  "LuccaStuart/portal-b2b-compra-demanda"
  "brunnoalexcson/portal-b2b-mercado-negociacao-pedidos"
  "ArrozbR/portal-b2b-logistica-transporte"
)

GH_APP_REPOS=(
  "Matheus-Allvz/Identity-Service"
  "davicalvarenga/Sistema-MicServ-SD"
  "LuccaStuart/portal-b2b-compra-demanda"
  "brunnoalexcson/portal-b2b-mercado-negociacao-pedidos"
  "ArrozbR/portal-b2b-logistica-transporte"
  "HugoParzival007/portal-b2b-UI-UX"
)

usage() {
  cat <<'EOF'
Uso: ./scripts/aws-ops.sh <comando> [opcoes]

Conexao interativa (SSM Session Manager):
  ssh <app1|app2|msg>                 Abre terminal interativo na EC2
  rds-tunnel [porta_local]            Abre tunel SSM local -> RDS:5432 (padrao: 5432)
  rds-creds                           Exibe endpoint e credenciais do RDS (Secrets Manager)
  pgadmin [porta_local]               Abre tunel SSM para o PgAdmin web na app1 (padrao: 5050)
  kafka-ui [porta_local]              Abre tunel SSM para o Kafka UI na app1 (padrao: 8090)
  uptime-kuma [porta_local]           Abre tunel SSM para o Uptime Kuma na app1 (padrao: 3001)

Status, validacao e monitoramento:
  status                              Status das EC2 (app1/app2/msg), SSM e RDS
  ps [app1|app2|msg|all]              Containers rodando em tabela compacta (padrao: all)
  check                               Valida infra completa na AWS (EC2, SSM, RDS, ALB, 301, health, containers)
  logs [app1|app2|msg|all] [svc] [N]  Ultimas N linhas de log (padrao: all, todos, 80)
  cw-logs [rds|list] [min]            Logs do CloudWatch (ex: cw-logs rds 30)

GitHub Actions (requer gh CLI autenticado):
  gh-secrets                          Atualiza AWS_ACCESS_KEY_ID/SECRET nos 8 repos via Terraform outputs
  gh-deploy [ref] [delay] [filtro]    Dispara workflows de deploy AWS nos repos (padrao: main, 12s)
  gh-runs                             Mostra status compacto das ultimas execucoes de deploy

Execucao remota e RDS (via SSM):
  exec <app1|app2|msg|apps> "<cmd>"   Executa comando shell e mostra saida
  sync                                Faz git pull em app1 e app2
  rds-init                            Roda aws-init-rds.sh na app1
  rds-migrate [ref]                   Roda aws-migrate-rds.sh na app1 (padrao: main)
  rds-reset                           Reseta portal_b2b do zero (pede confirmacao)

Exemplos:
  ./scripts/aws-ops.sh status
  ./scripts/aws-ops.sh ps
  ./scripts/aws-ops.sh check
  ./scripts/aws-ops.sh gh-secrets
  ./scripts/aws-ops.sh gh-deploy main 12
  ./scripts/aws-ops.sh gh-runs
  ./scripts/aws-ops.sh logs app1 gateway 150
EOF
}

require_aws() {
  if ! command -v aws >/dev/null 2>&1; then
    echo "ERRO: aws CLI nao encontrado no PATH." >&2
    exit 1
  fi
}

require_gh() {
  if ! command -v gh >/dev/null 2>&1; then
    echo "ERRO: GitHub CLI (gh) nao encontrado. Instale com: sudo apt install -y gh && gh auth login" >&2
    exit 1
  fi
  if ! gh auth status >/dev/null 2>&1; then
    echo "ERRO: gh CLI nao esta autenticado. Execute: gh auth login" >&2
    exit 1
  fi
}

require_terraform() {
  if ! command -v terraform >/dev/null 2>&1; then
    echo "ERRO: terraform nao encontrado no PATH." >&2
    exit 1
  fi
}

# Mapeia apelido amigavel -> valor da tag Node no Terraform
node_tag_value() {
  case "$1" in
    app1) echo "app1" ;;
    app2) echo "app2" ;;
    msg|rp-2|rp2) echo "rp-2" ;;
    *)
      echo "ERRO: No invalido '$1'. Use: app1, app2 ou msg." >&2
      exit 1
      ;;
  esac
}

# Busca InstanceId de uma EC2 running pela tag Ambiente + Node
get_instance_id() {
  local node_alias="$1"
  local node_tag
  node_tag=$(node_tag_value "${node_alias}")

  local id
  id=$(aws ec2 describe-instances \
    --region "${AWS_REGION}" \
    --filters \
      "Name=tag:Ambiente,Values=${ENVIRONMENT}" \
      "Name=tag:Node,Values=${node_tag}" \
      "Name=instance-state-name,Values=running" \
    --query "Reservations[0].Instances[0].InstanceId" \
    --output text)

  if [[ -z "${id}" || "${id}" == "None" ]]; then
    echo "ERRO: Nenhuma EC2 em execucao encontrada para '${node_alias}' (Ambiente=${ENVIRONMENT}, Node=${node_tag})." >&2
    exit 1
  fi
  echo "${id}"
}

# Executa um comando shell via SSM e imprime STDOUT/STDERR
run_ssm() {
  local target_spec="$1" # app1 | app2 | msg | apps | all
  local cmd_str="$2"
  local comment="${3:-aws-ops.sh}"

  local -a targets=()
  case "${target_spec}" in
    app1|app2|msg|rp-2|rp2)
      local id
      id=$(get_instance_id "${target_spec}")
      targets=(--instance-ids "${id}")
      ;;
    apps)
      targets=(--targets "Key=tag:Ambiente,Values=${ENVIRONMENT}" "Key=tag:Role,Values=Application")
      ;;
    all)
      targets=(--targets "Key=tag:Ambiente,Values=${ENVIRONMENT}")
      ;;
    *)
      echo "ERRO: Alvo invalido '${target_spec}'. Use: app1, app2, msg, apps ou all." >&2
      exit 1
      ;;
  esac

  local params_json
  params_json=$(python3 -c 'import json, sys; print(json.dumps({"commands": [sys.argv[1]]}))' "${cmd_str}")

  local cmd_id
  cmd_id=$(aws ssm send-command \
    --region "${AWS_REGION}" \
    --document-name "AWS-RunShellScript" \
    "${targets[@]}" \
    --comment "${comment}" \
    --parameters "${params_json}" \
    --query "Command.CommandId" \
    --output text)

  # Aguarda conclusao (timeout ~3 min)
  for _ in $(seq 1 60); do
    local statuses
    statuses=$(aws ssm list-command-invocations \
      --region "${AWS_REGION}" \
      --command-id "${cmd_id}" \
      --query "CommandInvocations[].Status" \
      --output text)
    if [[ -n "${statuses}" ]] && ! echo "${statuses}" | grep -qE "Pending|InProgress|Delayed"; then
      break
    fi
    sleep 3
  done

  local instance_ids
  instance_ids=$(aws ssm list-command-invocations \
    --region "${AWS_REGION}" \
    --command-id "${cmd_id}" \
    --query "CommandInvocations[].InstanceId" \
    --output text)

  if [[ -z "${instance_ids}" ]]; then
    echo "ERRO: Nenhuma instancia respondeu ao comando SSM (${cmd_id})." >&2
    exit 1
  fi

  local failed=0
  for iid in ${instance_ids}; do
    local name status stdout stderr
    name=$(aws ec2 describe-tags \
      --region "${AWS_REGION}" \
      --filters "Name=resource-id,Values=${iid}" "Name=key,Values=Name" \
      --query "Tags[0].Value" --output text 2>/dev/null || echo "${iid}")
    status=$(aws ssm get-command-invocation \
      --region "${AWS_REGION}" \
      --command-id "${cmd_id}" \
      --instance-id "${iid}" \
      --query "Status" --output text)

    echo "========================================================================"
    echo "  ${name} (${iid}) — Status: ${status}"
    echo "========================================================================"
    stdout=$(aws ssm get-command-invocation \
      --region "${AWS_REGION}" \
      --command-id "${cmd_id}" \
      --instance-id "${iid}" \
      --query "StandardOutputContent" --output text)
    if [[ -n "${stdout}" && "${stdout}" != "None" ]]; then
      echo "${stdout}"
    fi

    stderr=$(aws ssm get-command-invocation \
      --region "${AWS_REGION}" \
      --command-id "${cmd_id}" \
      --instance-id "${iid}" \
      --query "StandardErrorContent" --output text)
    if [[ -n "${stderr}" && "${stderr}" != "None" ]]; then
      echo "--- STDERR ---"
      echo "${stderr}"
    fi

    if [[ "${status}" != "Success" ]]; then
      failed=1
    fi
  done

  return "${failed}"
}

cmd_ssh() {
  local target="${1:?Informe o no: app1, app2 ou msg}"
  if ! command -v session-manager-plugin >/dev/null 2>&1; then
    echo "ERRO: 'session-manager-plugin' nao esta instalado." >&2
    echo "Instale em: https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html" >&2
    exit 1
  fi
  local id
  id=$(get_instance_id "${target}")
  echo "==> Conectando via SSM Session Manager em ${target} (${id})..."
  exec aws ssm start-session --region "${AWS_REGION}" --target "${id}"
}

cmd_rds_tunnel() {
  local local_port="${1:-5432}"
  if ! command -v session-manager-plugin >/dev/null 2>&1; then
    echo "ERRO: 'session-manager-plugin' nao esta instalado." >&2
    echo "Instale em: https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html" >&2
    exit 1
  fi

  local id=""
  id=$(aws ec2 describe-instances \
    --region "${AWS_REGION}" \
    --filters \
      "Name=tag:Ambiente,Values=${ENVIRONMENT}" \
      "Name=tag:Node,Values=app1" \
      "Name=instance-state-name,Values=running" \
    --query "Reservations[0].Instances[0].InstanceId" \
    --output text 2>/dev/null || true)

  if [[ -z "${id}" || "${id}" == "None" ]]; then
    id=$(aws ec2 describe-instances \
      --region "${AWS_REGION}" \
      --filters \
        "Name=tag:Ambiente,Values=${ENVIRONMENT}" \
        "Name=tag:Role,Values=Application" \
        "Name=instance-state-name,Values=running" \
      --query "Reservations[0].Instances[0].InstanceId" \
      --output text 2>/dev/null || true)
  fi

  if [[ -z "${id}" || "${id}" == "None" ]]; then
    echo "ERRO: Nenhuma EC2 de aplicacao (app1/app2) em execucao no ambiente '${ENVIRONMENT}'." >&2
    exit 1
  fi

  local rds_id="${PROJECT_NAME}-${ENVIRONMENT}-rds"
  local rds_host
  rds_host=$(aws rds describe-db-instances \
    --region "${AWS_REGION}" \
    --db-instance-identifier "${rds_id}" \
    --query "DBInstances[0].Endpoint.Address" \
    --output text)

  if [[ -z "${rds_host}" || "${rds_host}" == "None" ]]; then
    echo "ERRO: Nao foi possivel obter o endpoint do RDS '${rds_id}'." >&2
    exit 1
  fi

  local params_json
  params_json=$(printf '{"host":["%s"],"portNumber":["5432"],"localPortNumber":["%s"]}' "${rds_host}" "${local_port}")

  echo "========================================================================"
  echo "  Tunel SSM -> Amazon RDS (${rds_id})"
  echo "========================================================================"
  echo "  Ponte EC2   : ${id}"
  echo "  RDS Host    : ${rds_host}:5432"
  echo "  Local       : 127.0.0.1:${local_port}"
  echo "  Banco       : portal_b2b"
  echo "  SSL         : OBRIGATORIO (sslmode=require)"
  echo "  Credenciais : ./scripts/aws-ops.sh rds-creds"
  echo "========================================================================"
  echo "Mantenha este terminal aberto enquanto usa DBeaver / pgAdmin / psql."
  echo ""

  exec aws ssm start-session \
    --region "${AWS_REGION}" \
    --target "${id}" \
    --document-name "AWS-StartPortForwardingSessionToRemoteHost" \
    --parameters "${params_json}"
}

cmd_admin_tunnel() {
  local tool="$1"
  local remote_port="$2"
  local local_port="${3:-${remote_port}}"

  if ! command -v session-manager-plugin >/dev/null 2>&1; then
    echo "ERRO: 'session-manager-plugin' nao esta instalado." >&2
    echo "Instale em: https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html" >&2
    exit 1
  fi

  local id
  id=$(get_instance_id "app1")
  local params_json
  params_json=$(printf '{"portNumber":["%s"],"localPortNumber":["%s"]}' "${remote_port}" "${local_port}")

  echo "========================================================================"
  echo "  Tunel SSM -> ${tool} (app1 / ${id})"
  echo "========================================================================"
  echo "  URL Local   : http://127.0.0.1:${local_port}"
  case "${tool}" in
    PgAdmin)
      echo "  Login       : admin@portalb2b.com"
      echo "  Senha       : ./scripts/aws-ops.sh rds-creds (campo 'password')"
      ;;
    "Kafka UI")
      echo "  Usuario     : admin"
      echo "  Senha       : aws secretsmanager get-secret-value --region ${AWS_REGION} --secret-id ${PROJECT_NAME}/${ENVIRONMENT}/redpanda --query SecretString --output text | jq -r .super_password"
      ;;
  esac
  echo "========================================================================"
  echo "Mantenha este terminal aberto enquanto usa o ${tool}."
  echo ""

  exec aws ssm start-session \
    --region "${AWS_REGION}" \
    --target "${id}" \
    --document-name "AWS-StartPortForwardingSession" \
    --parameters "${params_json}"
}

cmd_rds_creds() {
  local secret_id="${PROJECT_NAME}/${ENVIRONMENT}/database"
  echo "==> Lendo segredo '${secret_id}' na regiao ${AWS_REGION}..."
  local raw
  raw=$(aws secretsmanager get-secret-value \
    --region "${AWS_REGION}" \
    --secret-id "${secret_id}" \
    --query "SecretString" \
    --output text)

  if command -v jq >/dev/null 2>&1; then
    echo "${raw}" | jq .
  elif command -v python3 >/dev/null 2>&1; then
    echo "${raw}" | python3 -m json.tool
  else
    echo "${raw}"
  fi
}

cmd_status() {
  echo "========================================================================"
  echo "  EC2 — Ambiente: ${ENVIRONMENT} (${AWS_REGION})"
  echo "========================================================================"
  aws ec2 describe-instances \
    --region "${AWS_REGION}" \
    --filters "Name=tag:Ambiente,Values=${ENVIRONMENT}" \
    --query "Reservations[].Instances[].{Name:Tags[?Key=='Name']|[0].Value,Node:Tags[?Key=='Node']|[0].Value,ID:InstanceId,State:State.Name,PrivateIP:PrivateIpAddress,Type:InstanceType}" \
    --output table

  echo ""
  echo "========================================================================"
  echo "  SSM Agent (Conectividade)"
  echo "========================================================================"
  aws ssm describe-instance-information \
    --region "${AWS_REGION}" \
    --query "InstanceInformationList[].{ID:InstanceId,PingStatus:PingStatus,Platform:PlatformName,Agent:AgentVersion}" \
    --output table

  echo ""
  echo "========================================================================"
  echo "  Amazon RDS"
  echo "========================================================================"
  aws rds describe-db-instances \
    --region "${AWS_REGION}" \
    --db-instance-identifier "${PROJECT_NAME}-${ENVIRONMENT}-rds" \
    --query "DBInstances[].{ID:DBInstanceIdentifier,Status:DBInstanceStatus,Engine:Engine,Version:EngineVersion,Class:DBInstanceClass,MultiAZ:MultiAZ,Endpoint:Endpoint.Address}" \
    --output table 2>/dev/null || echo "(RDS ${PROJECT_NAME}-${ENVIRONMENT}-rds nao encontrado)"
}

cmd_ps() {
  local target="${1:-all}"
  local ps_cmd
  read -r -d '' ps_cmd <<'PSCMD' || true
docker ps -a --format '{{.Names}}\t{{.Status}}\t{{.Image}}' | sort | awk -F'\t' '
BEGIN {
  printf "%-29s  %-27s  %s\n", "CONTAINER", "STATUS", "IMAGE"
  printf "%-29s  %-27s  %s\n", "-----------------------------", "---------------------------", "------------------------------------"
}
{
  st = $2
  gsub(/\(health: starting\)/, "(starting)", st)
  gsub(/Less than a second/, "<1s", st)
  img = $3
  sub(/^[^\/]+\.amazonaws\.com\//, "", img)
  sub(/^public\.ecr\.aws\/[^\/]+\//, "", img)
  sub(/^docker\.redpanda\.com\/[^\/]+\//, "", img)
  sub(/^portal-b2b\//, "", img)
  total++
  if (st ~ /^Up / && st !~ /unhealthy/) ok++
  else prob++
  printf "%-29s  %-27s  %s\n", $1, st, img
}
END {
  if (total == 0) print "(nenhum container encontrado)"
  else printf "\nResumo: %d container(s) | %d OK | %d problema(s)\n", total, ok, prob
}'
PSCMD

  case "${target}" in
    app1|app2|apps)
      run_ssm "${target}" "${ps_cmd}" "Docker PS (${target})"
      ;;
    msg|rp-2|rp2)
      run_ssm "msg" "${ps_cmd}" "Docker PS (msg)"
      ;;
    all)
      run_ssm "apps" "${ps_cmd}" "Docker PS (apps)"
      run_ssm "msg" "${ps_cmd}" "Docker PS (msg)"
      ;;
    *)
      echo "ERRO: Alvo invalido '${target}'. Use: app1, app2, msg ou all." >&2
      exit 1
      ;;
  esac
}

cmd_logs() {
  local target="${1:-all}"
  local service="${2:-}"
  local lines="${3:-80}"

  if [[ "${service}" =~ ^[0-9]+$ && -z "${3:-}" ]]; then
    lines="${service}"
    service=""
  fi

  case "${target}" in
    app1|app2|apps)
      if [[ -n "${service}" ]]; then
        run_ssm "${target}" \
          "cd /opt/portal-b2b && docker compose -f docker-compose.aws.yml --env-file .env --env-file .env.tags logs --tail=${lines} --no-color ${service}" \
          "Logs ${service} (${target})"
      else
        run_ssm "${target}" \
          "cd /opt/portal-b2b && docker compose -f docker-compose.aws.yml --env-file .env --env-file .env.tags logs --tail=${lines} --no-color" \
          "Logs all (${target})"
      fi
      ;;
    msg|rp-2|rp2)
      local container="${service:-redpanda-rp2}"
      run_ssm "msg" \
        "docker logs --tail=${lines} ${container} 2>&1 || docker ps --format '{{.Names}}' | xargs -r -I{} sh -c 'echo \"=== {} ===\"; docker logs --tail=${lines} {} 2>&1'" \
        "Logs msg"
      ;;
    all)
      if [[ -n "${service}" ]]; then
        run_ssm "apps" \
          "cd /opt/portal-b2b && docker compose -f docker-compose.aws.yml --env-file .env --env-file .env.tags logs --tail=${lines} --no-color ${service}" \
          "Logs ${service} (apps)"
      else
        run_ssm "apps" \
          "cd /opt/portal-b2b && docker compose -f docker-compose.aws.yml --env-file .env --env-file .env.tags logs --tail=${lines} --no-color" \
          "Logs all (apps)"
        run_ssm "msg" \
          "docker ps --format '{{.Names}}' | xargs -r -I{} sh -c 'echo \"=== {} ===\"; docker logs --tail=${lines} {} 2>&1'" \
          "Logs all (msg)"
      fi
      ;;
    *)
      echo "ERRO: Alvo invalido '${target}'. Use: app1, app2, msg ou all." >&2
      exit 1
      ;;
  esac
}

cmd_cw_logs() {
  local kind="${1:-list}"
  local since="${2:-30}m"

  case "${kind}" in
    list)
      echo "==> Log Groups no CloudWatch (${AWS_REGION}):"
      aws logs describe-log-groups \
        --region "${AWS_REGION}" \
        --query "logGroups[?contains(logGroupName, '${PROJECT_NAME}') || contains(logGroupName, 'rds')].logGroupName" \
        --output table
      ;;
    rds)
      local lg="/aws/rds/instance/${PROJECT_NAME}-${ENVIRONMENT}-rds/postgresql"
      echo "==> Ultimos logs do RDS (${lg}, ultimos ${since}):"
      aws logs tail "${lg}" --region "${AWS_REGION}" --since "${since}" --format short
      ;;
    *)
      echo "==> Ultimos logs de ${kind} (ultimos ${since}):"
      aws logs tail "${kind}" --region "${AWS_REGION}" --since "${since}" --format short
      ;;
  esac
}

cmd_rds_reset() {
  echo "ATENCAO: Isso vai APAGAR e RECRIAR o banco 'portal_b2b' do ZERO no RDS (${ENVIRONMENT})"
  echo "         e aplicar o baseline oficial de zzMaverick/BDSD."
  read -r -p "Digite RESETAR para confirmar: " confirm
  if [[ "${confirm}" != "RESETAR" ]]; then
    echo "Operacao cancelada."
    exit 1
  fi
  run_ssm "app1" \
    "/opt/portal-b2b/scripts/aws-init-rds.sh --reset-database --confirm-destroy" \
    "RDS Reset Total + Init BDSD"
}

cmd_gh_secrets() {
  require_gh
  require_terraform

  local tf_dir="${REPO_ROOT}/terraform/envs/${ENVIRONMENT}"
  if [[ ! -d "${tf_dir}" ]]; then
    echo "ERRO: Diretorio Terraform nao encontrado: ${tf_dir}" >&2
    exit 1
  fi

  echo "==> Lendo credenciais ci_deployer do Terraform (${ENVIRONMENT})..."
  local aws_key aws_secret
  aws_key=$(terraform -chdir="${tf_dir}" output -raw ci_deployer_access_key_id)
  aws_secret=$(terraform -chdir="${tf_dir}" output -raw ci_deployer_secret_access_key)

  if [[ -z "${aws_key}" || -z "${aws_secret}" ]]; then
    echo "ERRO: Outputs ci_deployer_access_key_id / ci_deployer_secret_access_key vazios." >&2
    exit 1
  fi

  local ok_count=0 fail_count=0
  echo ""
  printf "%-52s  %s\n" "REPOSITORIO" "RESULTADO"
  printf "%-52s  %s\n" "----------------------------------------------------" "---------"
  for repo in "${GH_ALL_REPOS[@]}"; do
    if printf '%s' "${aws_key}" | gh secret set AWS_ACCESS_KEY_ID --repo "${repo}" >/dev/null 2>&1 && \
       printf '%s' "${aws_secret}" | gh secret set AWS_SECRET_ACCESS_KEY --repo "${repo}" >/dev/null 2>&1; then
      printf "%-52s  [OK]\n" "${repo}"
      ok_count=$((ok_count + 1))
    else
      printf "%-52s  [ERRO - sem permissao admin?]\n" "${repo}"
      fail_count=$((fail_count + 1))
    fi
  done

  echo ""
  echo "Resumo Secrets: ${ok_count} OK | ${fail_count} erro(s)"
  [[ "${fail_count}" -eq 0 ]]
}

cmd_gh_deploy() {
  require_gh
  local ref="${1:-main}"
  local delay="${2:-12}"
  local filter="${3:-}"
  local filter_lc
  filter_lc=$(printf '%s' "${filter}" | tr '[:upper:]' '[:lower:]')

  local -a queue=()
  echo "==> Descobrindo workflows de deploy AWS ativos (branch=${ref}, intervalo=${delay}s)..."
  for repo in "${GH_APP_REPOS[@]}"; do
    local lines
    lines=$(gh workflow list --repo "${repo}" --json id,name,state \
      --jq '.[] | select(.state == "active" and (.name | ascii_downcase | contains("deploy")) and (.name | ascii_downcase | contains("aws")) and (.name | ascii_downcase | contains("vps") | not)) | "\(.id)\t\(.name)"' 2>/dev/null || true)

    if [[ -z "${lines}" ]]; then
      printf "  [AVISO] %-48s sem workflow AWS ativo\n" "${repo}"
      continue
    fi

    while IFS=$'\t' read -r wf_id wf_name; do
      [[ -z "${wf_id}" ]] && continue
      if [[ -n "${filter_lc}" ]]; then
        local hay
        hay=$(printf '%s %s' "${repo}" "${wf_name}" | tr '[:upper:]' '[:lower:]')
        [[ "${hay}" != *"${filter_lc}"* ]] && continue
      fi
      queue+=("${repo}|${wf_id}|${wf_name}")
    done <<< "${lines}"
  done

  local total="${#queue[@]}"
  if (( total == 0 )); then
    echo "Nenhum workflow de deploy AWS encontrado para disparar."
    return 1
  fi

  echo "==> Disparando ${total} workflow(s)..."
  local idx=0 ok_count=0 fail_count=0
  for item in "${queue[@]}"; do
    idx=$((idx + 1))
    IFS='|' read -r repo wf_id wf_name <<< "${item}"
    if gh workflow run "${wf_id}" --repo "${repo}" --ref "${ref}" >/dev/null 2>&1; then
      printf "  [%d/%d] [OK]   %-48s %s\n" "${idx}" "${total}" "${repo}" "${wf_name}"
      ok_count=$((ok_count + 1))
    else
      printf "  [%d/%d] [ERRO] %-48s %s\n" "${idx}" "${total}" "${repo}" "${wf_name}"
      fail_count=$((fail_count + 1))
    fi
    if (( idx < total && delay > 0 )); then
      sleep "${delay}"
    fi
  done

  echo ""
  echo "Resumo Deploy: ${ok_count}/${total} disparado(s) | ${fail_count} erro(s)"
  echo "Acompanhe com: make aws-workflows"
  [[ "${fail_count}" -eq 0 ]]
}

cmd_gh_runs() {
  require_gh
  echo "=================================================================================================="
  echo "  ULTIMAS EXECUCOES DE DEPLOY (GitHub Actions — AWS)"
  echo "=================================================================================================="
  printf "%-30s  %-42s  %-12s  %-10s\n" "REPOSITORIO" "WORKFLOW" "STATUS" "ATUALIZADO"
  printf "%-30s  %-42s  %-12s  %-10s\n" "------------------------------" "------------------------------------------" "------------" "----------"

  for repo in "${GH_APP_REPOS[@]}"; do
    local short_repo="${repo#*/}"
    local raw
    raw=$(gh run list --repo "${repo}" --limit 6 --json workflowName,status,conclusion,updatedAt 2>/dev/null || echo '[]')
    python3 - "${short_repo}" "${raw}" <<'PY'
import json, sys
repo = sys.argv[1]
runs = json.loads(sys.argv[2] or "[]")
seen = set()
printed = 0
for r in runs:
    wf = r.get("workflowName", "")
    wf_l = wf.lower()
    if "deploy" not in wf_l or "aws" not in wf_l or "vps" in wf_l:
        continue
    if wf in seen:
        continue
    seen.add(wf)
    status = r.get("status") or "-"
    concl = r.get("conclusion") or ""
    state = concl.upper() if status == "completed" and concl else status.upper()
    upd = (r.get("updatedAt") or "")[5:16].replace("T", " ")
    print(f"{repo[:30]:<30}  {wf[:42]:<42}  {state:<12}  {upd:<10}")
    printed += 1
if printed == 0:
    print(f"{repo[:30]:<30}  {'(nenhum deploy AWS registrado)':<42}  {'-':<12}  {'-':<10}")
PY
  done
}

cmd_check() {
  require_aws
  local pass=0 warn=0 fail=0

  log_pass() { printf "  [PASS] %s\n" "$1"; pass=$((pass + 1)); }
  log_warn() { printf "  [WARN] %s\n" "$1"; warn=$((warn + 1)); }
  log_fail() { printf "  [FAIL] %s\n" "$1"; fail=$((fail + 1)); }

  echo "========================================================================"
  echo "  VALIDACAO COMPLETA DA INFRAESTRUTURA AWS (${ENVIRONMENT} / ${AWS_REGION})"
  echo "========================================================================"

  # 1. Conta AWS ativa
  echo ""
  echo "1. Identidade AWS"
  local acct arn
  if acct=$(aws sts get-caller-identity --query "Account" --output text 2>/dev/null); then
    arn=$(aws sts get-caller-identity --query "Arn" --output text 2>/dev/null || echo "")
    log_pass "Conta ativa: ${acct} (${arn})"
  else
    log_fail "AWS CLI sem credenciais validas (aws sts get-caller-identity falhou)"
    echo "Abortando validacao."
    return 1
  fi

  # 2. EC2 & SSM
  echo ""
  echo "2. Instancias EC2 e SSM Agent"
  local ssm_online
  ssm_online=$(aws ssm describe-instance-information --region "${AWS_REGION}" \
    --query "InstanceInformationList[?PingStatus=='Online'].InstanceId" --output text 2>/dev/null || true)

  for node in app1 app2 rp-2; do
    local row iid state ip
    row=$(aws ec2 describe-instances --region "${AWS_REGION}" \
      --filters "Name=tag:Ambiente,Values=${ENVIRONMENT}" "Name=tag:Node,Values=${node}" \
      --query "Reservations[0].Instances[0].[InstanceId,State.Name,PrivateIpAddress]" --output text 2>/dev/null || true)
    read -r iid state ip <<< "${row}"

    if [[ -z "${iid}" || "${iid}" == "None" ]]; then
      log_fail "EC2 ${node}: nao encontrada"
      continue
    fi

    if [[ "${state}" == "running" ]]; then
      if grep -qw "${iid}" <<< "${ssm_online}"; then
        log_pass "EC2 ${node} (${iid}, ${ip}): running | SSM Online"
      else
        log_fail "EC2 ${node} (${iid}, ${ip}): running | SSM OFFLINE"
      fi
    elif [[ "${node}" == "app2" && "${ENVIRONMENT}" == "integracao" ]]; then
      log_warn "EC2 ${node} (${iid}, ${ip}): ${state} (modo economico integracao)"
    else
      log_fail "EC2 ${node} (${iid}, ${ip}): ${state}"
    fi
  done

  # 3. Amazon RDS
  echo ""
  echo "3. Amazon RDS PostgreSQL"
  local rds_id="${PROJECT_NAME}-${ENVIRONMENT}-rds"
  local rds_row rds_status rds_ver rds_maz rds_ep
  rds_row=$(aws rds describe-db-instances --region "${AWS_REGION}" \
    --db-instance-identifier "${rds_id}" \
    --query "DBInstances[0].[DBInstanceStatus,EngineVersion,MultiAZ,Endpoint.Address]" --output text 2>/dev/null || true)
  read -r rds_status rds_ver rds_maz rds_ep <<< "${rds_row}"

  if [[ "${rds_status}" == "available" ]]; then
    log_pass "RDS ${rds_id}: available (PostgreSQL ${rds_ver}, Multi-AZ=${rds_maz})"
  elif [[ -n "${rds_status}" && "${rds_status}" != "None" ]]; then
    log_fail "RDS ${rds_id}: status=${rds_status}"
  else
    log_fail "RDS ${rds_id}: nao encontrado"
  fi

  # 4. ALB & Target Group
  echo ""
  echo "4. Application Load Balancer (ALB) e Target Group"
  local alb_name="${PROJECT_NAME}-${ENVIRONMENT}-alb"
  local tg_name="${PROJECT_NAME}-${ENVIRONMENT}-tg"
  local alb_dns tg_arn
  alb_dns=$(aws elbv2 describe-load-balancers --region "${AWS_REGION}" --names "${alb_name}" \
    --query "LoadBalancers[0].DNSName" --output text 2>/dev/null || true)
  tg_arn=$(aws elbv2 describe-target-groups --region "${AWS_REGION}" --names "${tg_name}" \
    --query "TargetGroups[0].TargetGroupArn" --output text 2>/dev/null || true)

  if [[ -n "${alb_dns}" && "${alb_dns}" != "None" ]]; then
    log_pass "ALB DNS: https://${alb_dns}"
  else
    log_fail "ALB ${alb_name} nao encontrado"
  fi

  if [[ -n "${tg_arn}" && "${tg_arn}" != "None" ]]; then
    local th_json
    th_json=$(aws elbv2 describe-target-health --region "${AWS_REGION}" --target-group-arn "${tg_arn}" \
      --query "TargetHealthDescriptions[].{Id:Target.Id,State:TargetHealth.State,Reason:TargetHealth.Reason}" --output json 2>/dev/null || echo '[]')
    local healthy_cnt total_cnt summary
    read -r healthy_cnt total_cnt summary < <(python3 - "${th_json}" <<'PY'
import json, sys
items = json.loads(sys.argv[1] or "[]")
healthy = sum(1 for x in items if x.get("State") == "healthy")
parts = [f"{x['Id']}={x['State']}" for x in items]
print(healthy, len(items), ", ".join(parts) if parts else "nenhum")
PY
    )
    if (( healthy_cnt >= 1 )); then
      log_pass "Target Group (${healthy_cnt}/${total_cnt} healthy): ${summary}"
    else
      log_fail "Target Group (0/${total_cnt} healthy): ${summary}"
    fi
  else
    log_fail "Target Group ${tg_name} nao encontrado"
  fi

  # 5. Testes HTTP/HTTPS no ALB
  if [[ -n "${alb_dns}" && "${alb_dns}" != "None" ]]; then
    echo ""
    echo "5. Borda HTTPS, Redirect 301, Health Profundo e Balanceamento"

    local edge_host="${PUBLIC_DOMAIN:-}"
    if [[ -z "${edge_host}" ]]; then
      local tfvars_file="${REPO_ROOT}/terraform/envs/${ENVIRONMENT}/terraform.tfvars"
      if [[ -f "${tfvars_file}" ]]; then
        edge_host=$(awk -F= '/^[[:space:]]*domain_name[[:space:]]*=/{gsub(/["[:space:]]/,"",$2); print $2; exit}' "${tfvars_file}")
      fi
    fi
    if [[ -z "${edge_host}" || "${edge_host}" == *.local ]]; then
      edge_host="${alb_dns}"
    fi

    local http_headers http_code http_loc
    http_headers=$(curl -sSI --max-time 8 "http://${alb_dns}/" 2>/dev/null || true)
    http_code=$(printf '%s\n' "${http_headers}" | awk 'NR==1{print $2}')
    http_loc=$(printf '%s\n' "${http_headers}" | awk 'tolower($1)=="location:"{print $2}' | tr -d '\r')
    if [[ "${http_code}" == "301" && "${http_loc}" == https://* ]]; then
      log_pass "HTTP 80 -> HTTPS 443 redirect 301 OK (${http_loc})"
    else
      log_fail "Redirect HTTP->HTTPS falhou (HTTP ${http_code:-timeout}, Location=${http_loc:-vazio})"
    fi

    local ready_code
    ready_code=$(curl -ksS --max-time 10 -o /dev/null -w "%{http_code}" "https://${edge_host}/health/ready" 2>/dev/null || echo "000")
    if [[ "${ready_code}" == "200" ]]; then
      log_pass "HTTPS /health/ready (${edge_host}) retornou HTTP 200"
    else
      log_fail "HTTPS /health/ready (${edge_host}) retornou HTTP ${ready_code}"
    fi

    # Health profundo (?full=true) coletado internamente via SSM (nao exposto na borda publica)
    local full_json
    full_json=$(run_ssm app1 "docker exec portal-b2b-health-aggregator python3 -c \"import urllib.request; req=urllib.request.Request('http://127.0.0.1:8089/health/ready?full=true', headers={'X-Health-Details':'1'}); print(urllib.request.urlopen(req, timeout=10).read().decode())\"" "Health profundo interno" 2>/dev/null | grep -E '^\{' | tail -n 1 || echo '{}')
    if [[ -z "${full_json}" || "${full_json}" == "{}" ]]; then
      full_json=$(curl -ksS --max-time 15 "https://${edge_host}/health/ready" 2>/dev/null || echo '{}')
    fi
    local full_status db_st rp_st svc_up svc_total
    read -r full_status db_st rp_st svc_up svc_total < <(python3 - "${full_json}" <<'PY'
import json, sys
d = json.loads(sys.argv[1] or "{}")
checks = d.get("checks") or {}
raw_db = checks.get("database")
raw_rp = checks.get("redpanda")
db = raw_db.get("status", "UNKNOWN") if isinstance(raw_db, dict) else (str(raw_db) if raw_db else "UNKNOWN")
rp = raw_rp.get("status", "UNKNOWN") if isinstance(raw_rp, dict) else (str(raw_rp) if raw_rp else "UNKNOWN")
svcs = checks.get("services") or {}
if isinstance(svcs, dict) and "skipped" not in svcs:
    up = sum(1 for v in svcs.values() if isinstance(v, dict) and v.get("status") == "UP")
    tot = len(svcs)
else:
    up, tot = 0, 0
print(d.get("status", "UNKNOWN"), db, rp, up, tot)
PY
    )

    if [[ "${db_st}" == "UP" ]]; then
      log_pass "Dependencia Database (RDS): UP"
    else
      log_fail "Dependencia Database (RDS): ${db_st}"
    fi

    if [[ "${rp_st}" == "UP" ]]; then
      log_pass "Dependencia Redpanda (Kafka): UP"
    else
      log_fail "Dependencia Redpanda (Kafka): ${rp_st}"
    fi

    if (( svc_total > 0 && svc_up == svc_total )); then
      log_pass "Microsservicos (/health/ready?full=true): ${svc_up}/${svc_total} UP"
    elif (( svc_total > 0 )); then
      log_warn "Microsservicos (/health/ready?full=true): ${svc_up}/${svc_total} UP"
    else
      log_warn "Microsservicos: nao retornados por /health/ready?full=true"
    fi

    # Tabela compacta dos 9 servicos
    python3 - "${full_json}" <<'PY'
import json, sys
d = json.loads(sys.argv[1] or "{}")
svcs = (d.get("checks") or {}).get("services") or {}
if isinstance(svcs, dict) and svcs and "skipped" not in svcs:
    print("")
    print(f"    {'SERVICO':<30}  {'STATUS':<8}  DETALHE")
    print(f"    {'-'*30}  {'-'*8}  {'-'*40}")
    for k in sorted(svcs.keys()):
        v = svcs[k]
        st = v.get("status", "?") if isinstance(v, dict) else str(v)
        det = v.get("detail", "") if isinstance(v, dict) else ""
        if len(det) > 55:
            det = det[:52] + "..."
        print(f"    {k:<30}  {st:<8}  {det}")
PY

    # Balanceamento app1 <-> app2
    echo ""
    local served_counts
    served_counts=$(
      for _ in $(seq 1 6); do
        (curl -ksSI --max-time 5 "https://${edge_host}/health" 2>/dev/null || true) \
          | awk 'tolower($1)=="x-served-by:"{gsub(/\r/,"",$2); print $2}'
      done | sort | uniq -c | awk '{printf "%s=%s ", $2, $1}'
    )
    if [[ -n "${served_counts}" ]]; then
      if [[ "${served_counts}" == *"app1="* && "${served_counts}" == *"app2="* ]]; then
        log_pass "Balanceamento ALB (6 reqs): ${served_counts}"
      else
        log_warn "Balanceamento ALB (6 reqs): ${served_counts}(apenas 1 no respondendo)"
      fi
    else
      log_fail "Balanceamento ALB: header X-Served-By ausente"
    fi
  fi

  # 6. Containers nas EC2s ativas
  echo ""
  echo "6. Containers nas EC2s (visao compacta)"
  cmd_ps all || log_warn "Nao foi possivel listar containers em algum no"

  echo ""
  echo "========================================================================"
  echo "  RESUMO DA VALIDACAO: ${pass} PASS | ${warn} WARN | ${fail} FAIL"
  echo "========================================================================"
  [[ "${fail}" -eq 0 ]]
}

main() {
  local subcmd="${1:-help}"
  shift || true

  case "${subcmd}" in
    -h|--help|help)
      usage
      exit 0
      ;;
    gh-secrets)
      cmd_gh_secrets
      exit $?
      ;;
    gh-deploy)
      cmd_gh_deploy "$@"
      exit $?
      ;;
    gh-runs)
      cmd_gh_runs
      exit $?
      ;;
    check)
      cmd_check
      exit $?
      ;;
  esac

  require_aws

  case "${subcmd}" in
    ssh|connect)
      cmd_ssh "$@"
      ;;
    rds-tunnel|tunnel-rds)
      cmd_rds_tunnel "$@"
      ;;
    pgadmin)
      cmd_admin_tunnel "PgAdmin" "5050" "${1:-5050}"
      ;;
    kafka-ui|kafka)
      cmd_admin_tunnel "Kafka UI" "8090" "${1:-8090}"
      ;;
    uptime-kuma|kuma)
      cmd_admin_tunnel "Uptime Kuma" "3001" "${1:-3001}"
      ;;
    rds-creds|db-creds)
      cmd_rds_creds
      ;;
    status)
      cmd_status
      ;;
    ps)
      cmd_ps "$@"
      ;;
    logs)
      cmd_logs "$@"
      ;;
    cw-logs)
      cmd_cw_logs "$@"
      ;;
    exec)
      local target="${1:?Informe o alvo: app1, app2, msg, apps ou all}"
      local cmd_str="${2:?Informe o comando entre aspas}"
      run_ssm "${target}" "${cmd_str}" "Exec manual (${target})"
      ;;
    sync)
      run_ssm "apps" \
        "cd /opt/portal-b2b && git pull --ff-only && chmod +x scripts/aws-*.sh" \
        "Git pull apps"
      ;;
    rds-init)
      run_ssm "app1" "/opt/portal-b2b/scripts/aws-init-rds.sh" "RDS Init"
      ;;
    rds-migrate)
      local ref="${1:-main}"
      run_ssm "app1" "/opt/portal-b2b/scripts/aws-migrate-rds.sh --ref ${ref}" "RDS Migrate (${ref})"
      ;;
    rds-reset)
      cmd_rds_reset
      ;;
    *)
      echo "ERRO: Comando desconhecido '${subcmd}'." >&2
      echo ""
      usage
      exit 1
      ;;
  esac
}

main "$@"
