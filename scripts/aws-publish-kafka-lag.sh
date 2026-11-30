#!/usr/bin/env bash
# ==============================================================================
# Publica ConsumerLag do Redpanda no Amazon CloudWatch (RNF-33)
# Executado periodicamente (60s) via systemd timer na EC2 de mensageria (rp-2).
#
# Variáveis de ambiente opcionais:
#   ENVIRONMENT   (default: integracao)
#   AWS_REGION    (default: us-east-2)
#   KAFKA_BROKERS (default: localhost:19092)
# ==============================================================================

set -euo pipefail

ENVIRONMENT="${ENVIRONMENT:-integracao}"
AWS_REGION="${AWS_REGION:-us-east-2}"
KAFKA_BROKERS="${KAFKA_BROKERS:-localhost:19092}"
NAMESPACE="PortalB2B/${ENVIRONMENT}"

run_rpk() {
  if command -v rpk >/dev/null 2>&1; then
    rpk "$@" --brokers "${KAFKA_BROKERS}"
  else
    local container
    container=$(docker ps --format '{{.Names}}' | grep -E 'redpanda|rp-2' | head -n1 || true)
    if [[ -z "${container}" ]]; then
      echo "[ERRO] rpk nao encontrado no host nem em container Redpanda ativo." >&2
      return 1
    fi
    docker exec "${container}" rpk "$@" --brokers "${KAFKA_BROKERS}"
  fi
}

# Lista todos os consumer groups ativos (ignora linha de cabeçalho BROKER/GROUP)
GROUPS=$(run_rpk group list 2>/dev/null | awk 'NR>1 && $2 != "" {print $2}' | sort -u || true)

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
