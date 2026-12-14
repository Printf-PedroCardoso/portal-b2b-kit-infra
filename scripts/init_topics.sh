#!/usr/bin/env bash
# ==============================================================================
# Script de Inicialização dos 31 Tópicos Oficiais + DLTs + Schema Registry BACKWARD
# Atende a: CT-E09 (15 tópicos oficiais + extensões documentadas, 3 partições),
#           RFI-07 (replicação 3), RNF-42 (min.insync.replicas=2),
#           RNF-43 (retenção 7d / DLT 14d), RNF-11 (max.message.bytes=262144),
#           RNF-20 (suporte a TLS + SASL/SCRAM-SHA-256), CT-E07 (BACKWARD).
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# Carrega variáveis do .env de forma segura (sem 'source', evitando erro se senhas contiverem ; & $ !)
# sem sobrescrever variáveis já definidas no ambiente de chamada.
if [[ -f "${REPO_ROOT}/.env" ]]; then
  while IFS= read -r line || [[ -n "${line}" ]]; do
    line="${line%$'\r'}"
    [[ "${line}" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] || continue
    key="${line%%=*}"
    val="${line#*=}"
    if [[ "${val}" =~ ^\".*\"$ || "${val}" =~ ^\'.*\'$ ]]; then
      val="${val:1:${#val}-2}"
    fi
    if [[ -z "${!key+x}" ]]; then
      export "${key}=${val}"
    fi
  done < "${REPO_ROOT}/.env"
fi

BROKERS="${KAFKA_BOOTSTRAP_SERVERS:-localhost:19092}"
SCHEMA_REGISTRY="${SCHEMA_REGISTRY_URL:-http://localhost:18081}"
PARTITIONS="${KAFKA_PARTITIONS:-3}"                 # CT-E09: 3 partições
REPLICATION="${KAFKA_REPLICATION_FACTOR:-3}"        # RFI-07: fator de replicação 3
MIN_ISR="${MIN_INSYNC_REPLICAS:-2}"                 # RNF-42: min.insync.replicas=2
MAX_MSG_BYTES="${KAFKA_MAX_MESSAGE_BYTES:-262144}"  # RNF-11: evento <= 256 KB
SECURITY_PROTOCOL="${KAFKA_SECURITY_PROTOCOL:-SASL_SSL}"
RP_USER="${REDPANDA_SUPERUSER:-admin}"
RP_PASS="${REDPANDA_SUPERUSER_PASSWORD:-}"
RP_CA_LOCAL="${KAFKA_SSL_CAFILE:-${REPO_ROOT}/certs/redpanda/ca.crt}"

# Quando executado em single-broker (ex: AWS integracao em modo economia), ajusta ISR automaticamente
if (( REPLICATION < 2 )); then
  MIN_ISR=1
fi

TOPICS=(
  # 15 Tópicos oficiais de negócio (CT-E09)
  "empresa_cadastrada"
  "produto_cadastrado"
  "fornecimento_criado"
  "estoque_atualizado"
  "demanda_criada"
  "demanda_recorrente_gerada"
  "modo_negociacao_definido"
  "leilao_iniciado"
  "lance_realizado"
  "negociacao_fechada"
  "pedido_criado"
  "pedido_atualizado"
  "solicitacao_frete_criada"
  "cotacao_recebida"
  "frete_selecionado"
  # Tópicos de governança e segurança do Identity-Service (issues #2 e #10)
  "tenant_bloqueado"
  "usuario_bloqueado"
  "sessao_comprometida"
  "usuario_cadastrado"
  # Tópicos de Logística e Transporte (issue #5)
  "rastreio_atualizado"
  "entrega_concluida"
  "frete_indisponivel"
  "relogio_ajustado"
  # Tópicos de Fornecimento e Produtos (issue #8)
  "produto_atualizado"
  "produto_excluido"
  "fornecimento_atualizado"
  "reserva_estoque_recusada"
  # Tópicos de Compra, Demanda e Mercado (issue #9)
  "demanda_cancelada"
  # Tópicos de Negociação e Pedidos (issue #3)
  "pedido_temporario_solicitado"
)

# Tópicos compactados por chave (cleanup.policy=compact, sem retention.ms destrutivo)
COMPACT_TOPICS=(
  # Estado completo da empresa/tenant publicado pelo Identity-Service (EV-06, issue #15)
  "empresa_atualizada"
  # Estado da conta do usuário sem PII publicado pelo Identity-Service (EV-07, issue #20)
  "usuario_atualizado"
)

DLT_TOPICS=(
  "usuarios.dlt"
  "produtos.dlt"
  "fornecimentos.dlt"
  "demanda.dlt"
  "mercado.dlt"
  "negociacao.dlt"
  "pedidos.dlt"
  "logistica.dlt"
  "transportadoras.dlt"
)

# Monta flags de autenticação/TLS conforme SECURITY_PROTOCOL (RNF-20)
build_rpk_auth_flags() {
  local ca_path="$1"
  local -a flags=()
  if [[ "${SECURITY_PROTOCOL}" == "SASL_SSL" || "${SECURITY_PROTOCOL}" == "SSL" ]]; then
    flags+=(--tls-enabled)
    if [[ -n "${ca_path}" ]]; then
      flags+=(--tls-truststore "${ca_path}")
    fi
  fi
  if [[ "${SECURITY_PROTOCOL}" == "SASL_SSL" || "${SECURITY_PROTOCOL}" == "SASL_PLAINTEXT" ]]; then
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
  if command -v rpk &> /dev/null && ! docker ps 2>/dev/null | grep -q portal-b2b-rp-0; then
    mapfile -t extra_flags < <(build_rpk_auth_flags "${RP_CA_LOCAL}")
    rpk "$@" --brokers "${BROKERS}" ${extra_flags[@]+"${extra_flags[@]}"}
  elif command -v docker &> /dev/null && docker ps 2>/dev/null | grep -q portal-b2b-rp-0; then
    mapfile -t extra_flags < <(build_rpk_auth_flags "/etc/redpanda/certs/ca.crt")
    docker exec portal-b2b-rp-0 rpk "$@" --brokers "rp-0:9092,rp-1:9092,rp-2:9092" ${extra_flags[@]+"${extra_flags[@]}"}
  elif command -v docker &> /dev/null && docker ps 2>/dev/null | grep -qE 'redpanda'; then
    local cname
    cname=$(docker ps --format '{{.Names}}' | grep -E 'redpanda' | head -n1)
    mapfile -t extra_flags < <(build_rpk_auth_flags "/etc/redpanda/certs/ca.crt")
    docker exec "${cname}" rpk "$@" --brokers "${BROKERS}" ${extra_flags[@]+"${extra_flags[@]}"}
  else
    echo "    [AVISO] rpk não encontrado localmente e nenhum container Redpanda ativo." >&2
    return 1
  fi
}

# 1. Garante usuário SCRAM-SHA-256 quando SASL estiver habilitado (RNF-20)
if [[ "${SECURITY_PROTOCOL}" == "SASL_SSL" || "${SECURITY_PROTOCOL}" == "SASL_PLAINTEXT" ]]; then
  if [[ -n "${RP_PASS}" ]]; then
    echo "==> Garantindo usuário SASL/SCRAM-SHA-256 '${RP_USER}' no Redpanda (RNF-20)..."
    if command -v docker &> /dev/null && docker ps 2>/dev/null | grep -q portal-b2b-rp-0; then
      docker exec portal-b2b-rp-0 rpk security user create "${RP_USER}" \
        --password "${RP_PASS}" \
        --mechanism scram-sha-256 \
        --api-urls http://127.0.0.1:9644 2>/dev/null || true
    elif command -v rpk &> /dev/null; then
      rpk security user create "${RP_USER}" \
        --password "${RP_PASS}" \
        --mechanism scram-sha-256 \
        --api-urls http://127.0.0.1:9644 2>/dev/null || true
    fi
  fi
fi

# 2. Cria/ajusta os 29 tópicos oficiais com retenção 7d (CT-E09, RFI-07, RNF-42, RNF-43, RNF-11)
echo "==> Inicializando ${#TOPICS[@]} tópicos oficiais no Redpanda (partições=${PARTITIONS}, réplicas=${REPLICATION}, min.isr=${MIN_ISR}, retenção=7d, max.bytes=${MAX_MSG_BYTES})..."
for topic in "${TOPICS[@]}"; do
  echo "--> Tópico: ${topic}"
  run_rpk topic create "${topic}" \
    --partitions "${PARTITIONS}" \
    --replicas "${REPLICATION}" \
    --topic-config "retention.ms=604800000" \
    --topic-config "min.insync.replicas=${MIN_ISR}" \
    --topic-config "max.message.bytes=${MAX_MSG_BYTES}" 2>/dev/null || \
  run_rpk topic alter-config "${topic}" \
    --set "retention.ms=604800000" \
    --set "min.insync.replicas=${MIN_ISR}" \
    --set "max.message.bytes=${MAX_MSG_BYTES}" 2>/dev/null || true
done

# 2.1 Cria/ajusta tópicos compactados (cleanup.policy=compact, issues #15, #20)
echo "==> Inicializando ${#COMPACT_TOPICS[@]} tópico(s) compactado(s) no Redpanda (partições=${PARTITIONS}, réplicas=${REPLICATION}, min.isr=${MIN_ISR}, cleanup.policy=compact)..."
for topic in "${COMPACT_TOPICS[@]}"; do
  echo "--> Tópico compactado: ${topic}"
  run_rpk topic create "${topic}" \
    --partitions "${PARTITIONS}" \
    --replicas "${REPLICATION}" \
    --topic-config "cleanup.policy=compact" \
    --topic-config "min.insync.replicas=${MIN_ISR}" \
    --topic-config "max.message.bytes=${MAX_MSG_BYTES}" 2>/dev/null || \
  run_rpk topic alter-config "${topic}" \
    --set "cleanup.policy=compact" \
    --set "min.insync.replicas=${MIN_ISR}" \
    --set "max.message.bytes=${MAX_MSG_BYTES}" 2>/dev/null || true
done

# 3. Cria/ajusta os 9 tópicos DLT (retenção 14d, RNF-43)
echo "==> Inicializando ${#DLT_TOPICS[@]} tópicos DLT (retenção=14d)..."
for dlt in "${DLT_TOPICS[@]}"; do
  run_rpk topic create "${dlt}" \
    --partitions 1 \
    --replicas "${REPLICATION}" \
    --topic-config "retention.ms=1209600000" \
    --topic-config "min.insync.replicas=${MIN_ISR}" \
    --topic-config "max.message.bytes=${MAX_MSG_BYTES}" 2>/dev/null || \
  run_rpk topic alter-config "${dlt}" \
    --set "retention.ms=1209600000" \
    --set "min.insync.replicas=${MIN_ISR}" \
    --set "max.message.bytes=${MAX_MSG_BYTES}" 2>/dev/null || true
done

# 4. Configura política global BACKWARD no Schema Registry (CT-E07)
echo "==> Configurando política global de compatibilidade BACKWARD no Schema Registry (${SCHEMA_REGISTRY})..."
SR_ENDPOINT="${SCHEMA_REGISTRY}"
if [[ "${SR_ENDPOINT}" == *"rp-0:"* ]] && ! getent hosts rp-0 >/dev/null 2>&1; then
  SR_ENDPOINT="http://127.0.0.1:18081"
fi
if command -v curl &> /dev/null; then
  curl -fsS -X PUT "${SR_ENDPOINT}/config" \
    -H "Content-Type: application/vnd.schemaregistry.v1+json" \
    -d '{"compatibility":"BACKWARD"}' >/dev/null && \
    echo "    Schema Registry configurado com compatibility=BACKWARD (CT-E07)." || \
    echo "    [AVISO] Não foi possível contatar o Schema Registry em ${SR_ENDPOINT}."
fi

echo "==> Tópicos, DLTs e Schema Registry inicializados com sucesso!"
