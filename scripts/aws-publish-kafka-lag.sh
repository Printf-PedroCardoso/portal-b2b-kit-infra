#!/usr/bin/env bash
# ==============================================================================
# Publica ConsumerLag do Redpanda no Amazon CloudWatch (RNF-33)
# Executado periodicamente (60s) via systemd timer na EC2 de mensageria (rp-2).
# Suporta automaticamente PLAINTEXT (dev/integracao) e TLS + SASL/SCRAM-SHA-256
# (producao/HA — RNF-20).
#
# Variáveis de ambiente opcionais:
#   ENVIRONMENT             (default: integracao)
#   AWS_REGION              (default: us-east-2)
#   KAFKA_BROKERS           (default: localhost:19092)
#   KAFKA_SECURITY_PROTOCOL (auto-detecta SASL_SSL se CA existir; ou PLAINTEXT)
#   KAFKA_SSL_CAFILE        (default: /opt/portal-b2b/certs/redpanda/ca.crt)
# ==============================================================================

set -euo pipefail

ENVIRONMENT="${ENVIRONMENT:-integracao}"
AWS_REGION="${AWS_REGION:-us-east-2}"
KAFKA_BROKERS="${KAFKA_BROKERS:-localhost:19092}"
KAFKA_SSL_CAFILE="${KAFKA_SSL_CAFILE:-/opt/portal-b2b/certs/redpanda/ca.crt}"
NAMESPACE="PortalB2B/${ENVIRONMENT}"
PROJECT_NAME="portal-b2b"

# Auto-detecta modo TLS/SASL caso o certificado do cluster 2+1 exista no host
if [[ -z "${KAFKA_SECURITY_PROTOCOL:-}" ]]; then
  if [[ -f "${KAFKA_SSL_CAFILE}" ]]; then
    KAFKA_SECURITY_PROTOCOL="SASL_SSL"
  else
    KAFKA_SECURITY_PROTOCOL="PLAINTEXT"
  fi
fi

RP_USER="${REDPANDA_SUPERUSER:-}"
RP_PASS="${REDPANDA_SUPERUSER_PASSWORD:-}"

if [[ "${KAFKA_SECURITY_PROTOCOL}" == "SASL_SSL" || "${KAFKA_SECURITY_PROTOCOL}" == "SASL_PLAINTEXT" ]]; then
  if [[ -z "${RP_USER}" || -z "${RP_PASS}" ]]; then
    RP_JSON=$(aws secretsmanager get-secret-value \
      --region "${AWS_REGION}" \
      --secret-id "${PROJECT_NAME}/${ENVIRONMENT}/redpanda" \
      --query SecretString --output text 2>/dev/null || echo '{}')
    RP_USER="${RP_USER:-$(echo "${RP_JSON}" | jq -r '.super_user // "admin"')}"
    RP_PASS="${RP_PASS:-$(echo "${RP_JSON}" | jq -r '.super_password // ""')}"
  fi
fi

build_rpk_auth_flags() {
  local ca_path="$1"
  local -a flags=()
  if [[ "${KAFKA_SECURITY_PROTOCOL}" == "SASL_SSL" || "${KAFKA_SECURITY_PROTOCOL}" == "SSL" ]]; then
    flags+=(--tls-enabled)
    if [[ -n "${ca_path}" ]]; then
      flags+=(--tls-truststore "${ca_path}")
    fi
  fi
  if [[ "${KAFKA_SECURITY_PROTOCOL}" == "SASL_SSL" || "${KAFKA_SECURITY_PROTOCOL}" == "SASL_PLAINTEXT" ]]; then
    if [[ -n "${RP_PASS}" ]]; then
      flags+=(--user "${RP_USER}" --password "${RP_PASS}" --sasl-mechanism SCRAM-SHA-256)
    fi
  fi
  if (( ${#flags[@]} > 0 )); then
    printf '%s\n' "${flags[@]}"
  fi
}

run_rpk() {
  local -a extra_flags=()
  if command -v rpk >/dev/null 2>&1; then
    mapfile -t extra_flags < <(build_rpk_auth_flags "${KAFKA_SSL_CAFILE}")
    rpk "$@" --brokers "${KAFKA_BROKERS}" ${extra_flags[@]+"${extra_flags[@]}"}
  else
    local container
    container=$(docker ps --format '{{.Names}}' | grep -E 'redpanda|rp-2' | head -n1 || true)
    if [[ -z "${container}" ]]; then
      echo "[ERRO] rpk nao encontrado no host nem em container Redpanda ativo." >&2
      return 1
    fi
    mapfile -t extra_flags < <(build_rpk_auth_flags "/etc/redpanda/certs/ca.crt")
    docker exec "${container}" rpk "$@" --brokers "${KAFKA_BROKERS}" ${extra_flags[@]+"${extra_flags[@]}"}
  fi
}

# Lista todos os consumer groups ativos (ignora linha de cabeçalho BROKER/GROUP)
GROUPS=""
GROUPS=$(run_rpk group list 2>/dev/null | awk 'NR>1 && $2 != "" {print $2}' | sort -u) || true

MAX_LAG=0

if [[ -n "${GROUPS}" ]]; then
  while IFS= read -r group; do
    [[ -z "${group}" ]] && continue

    # Soma a coluna LAG (5ª coluna da tabela TOPIC PARTITION CURRENT-OFFSET LOG-END-OFFSET LAG ...)
    GROUP_LAG=$(run_rpk group describe "${group}" 2>/dev/null | awk '
      /^TOPIC[[:space:]]+PARTITION/ { in_table=1; next }
      in_table && NF >= 5 && $5 ~ /^[0-9]+$/ { sum += $5 }
      END { print sum + 0 }
    ')

    GROUP_LAG="${GROUP_LAG:-0}"

    aws cloudwatch put-metric-data \
      --region "${AWS_REGION}" \
      --namespace "${NAMESPACE}" \
      --metric-name "ConsumerLag" \
      --dimensions "Name=ConsumerGroup,Value=${group}" \
      --unit "Count" \
      --value "${GROUP_LAG}"

    if (( GROUP_LAG > MAX_LAG )); then
      MAX_LAG="${GROUP_LAG}"
    fi
  done <<< "${GROUPS}"
fi

# Publica métrica agregada máxima (sem dimensão) usada pelo alarme kafka-consumer-lag-alarm (RNF-33)
aws cloudwatch put-metric-data \
  --region "${AWS_REGION}" \
  --namespace "${NAMESPACE}" \
  --metric-name "ConsumerLag" \
  --unit "Count" \
  --value "${MAX_LAG}"
