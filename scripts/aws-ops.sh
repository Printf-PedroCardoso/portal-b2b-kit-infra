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

usage() {
  cat <<'EOF'
Uso: ./scripts/aws-ops.sh <comando> [opcoes]

Conexao interativa (SSM Session Manager):
  ssh <app1|app2|msg>                 Abre terminal interativo na EC2
  rds-tunnel [porta_local]            Abre tunel SSM local -> RDS:5432 (padrao: 5432)
  rds-creds                           Exibe endpoint e credenciais do RDS (Secrets Manager)

Status e monitoramento:
  status                              Status das EC2 (app1/app2/msg), SSM e RDS
  ps [app1|app2|msg|all]              Containers rodando (padrao: all)
  logs [app1|app2|msg|all] [svc] [N]  Ultimas N linhas de log (padrao: all, todos, 80)
  cw-logs [rds|list] [min]            Logs do CloudWatch (ex: cw-logs rds 30)

Execucao remota e RDS (via SSM):
  exec <app1|app2|msg|apps> "<cmd>"   Executa comando shell e mostra saida
  sync                                Faz git pull em app1 e app2
  rds-init                            Roda aws-init-rds.sh na app1
  rds-migrate [ref]                   Roda aws-migrate-rds.sh na app1 (padrao: main)
  rds-reset                           Reseta portal_b2b do zero (pede confirmacao)

Exemplos:
  ./scripts/aws-ops.sh ssh app1
  ./scripts/aws-ops.sh rds-tunnel 5432
  ./scripts/aws-ops.sh rds-creds
  ./scripts/aws-ops.sh ssh msg
  ./scripts/aws-ops.sh status
  ./scripts/aws-ops.sh ps
  ./scripts/aws-ops.sh logs app1 gateway 150
  ./scripts/aws-ops.sh logs msg
  ./scripts/aws-ops.sh exec app1 "df -h && free -h"
  ./scripts/aws-ops.sh rds-migrate main
EOF
}

require_aws() {
  if ! command -v aws >/dev/null 2>&1; then
    echo "ERRO: aws CLI nao encontrado no PATH." >&2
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
  case "${target}" in
    app1|app2|apps)
      run_ssm "${target}" \
        "cd /opt/portal-b2b && docker compose -f docker-compose.aws.yml --env-file .env --env-file .env.tags ps" \
        "Docker PS (${target})"
      ;;
    msg|rp-2|rp2)
      run_ssm "msg" "docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'" "Docker PS (msg)"
      ;;
    all)
      run_ssm "apps" \
        "cd /opt/portal-b2b && docker compose -f docker-compose.aws.yml --env-file .env --env-file .env.tags ps" \
        "Docker PS (apps)"
      run_ssm "msg" \
        "docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'" \
        "Docker PS (msg)"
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

main() {
  local subcmd="${1:-help}"
  shift || true

  case "${subcmd}" in
    -h|--help|help)
      usage
      exit 0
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
