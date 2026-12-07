#!/usr/bin/env bash
# ==============================================================================
# Bootstrap do Cluster Redpanda 3 Nós (Topologia 2+1) + TLS + SASL/SCRAM-SHA-256 na AWS
# Atende a: RFI-07 (RF=3, ISR=3), RNF-04, RNF-20 (TLS + SCRAM-SHA-256), RNF-42.
#
# Topologia:
#   - msg  -> node-id=2 (rp-2, seed primário, Schema Registry 18081 + Redis 6379)
#   - app1 -> node-id=0 (rp-0, container redpanda-node via profile redpanda-cluster)
#   - app2 -> node-id=1 (rp-1, container redpanda-node via profile redpanda-cluster)
#
# Uso (executado em cada EC2 durante a transição para produção / HA):
#   sudo ./scripts/aws-setup-redpanda-cluster.sh <role: msg|app1|app2> <MSG_IP> <APP1_IP> <APP2_IP> [REGION] [ENV]
# ==============================================================================

set -euo pipefail

ROLE="${1:?Informe o papel do nó: msg | app1 | app2}"
MSG_IP="${2:?Informe o IP privado da EC2 msg (rp-2)}"
APP1_IP="${3:?Informe o IP privado da EC2 app1 (rp-0)}"
APP2_IP="${4:?Informe o IP privado da EC2 app2 (rp-1)}"
AWS_REGION="${5:-us-east-2}"
ENVIRONMENT="${6:-prod}"
PROJECT_NAME="portal-b2b"
CERT_DIR="/opt/portal-b2b/certs/redpanda"

if [[ "${ROLE}" != "msg" && "${ROLE}" != "app1" && "${ROLE}" != "app2" ]]; then
  echo "ERRO: Papel inválido '${ROLE}'. Use: msg, app1 ou app2." >&2
  exit 1
fi

echo "==> [1/4] Buscando credenciais SASL/SCRAM no AWS Secrets Manager (${PROJECT_NAME}/${ENVIRONMENT}/redpanda)..."
RP_JSON=$(aws secretsmanager get-secret-value \
  --region "${AWS_REGION}" \
  --secret-id "${PROJECT_NAME}/${ENVIRONMENT}/redpanda" \
  --query SecretString --output text)

RP_USER=$(echo "${RP_JSON}" | jq -r '.super_user')
RP_PASS=$(echo "${RP_JSON}" | jq -r '.super_password')
export TRUSTSTORE_PASS="${KAFKA_TRUSTSTORE_PASSWORD:-${RP_PASS}}"

generate_truststore_p12() {
  rm -f "${CERT_DIR}/truststore.p12"
  if command -v keytool >/dev/null 2>&1; then
    keytool -importcert -noprompt -trustcacerts \
      -alias portal-b2b-ca \
      -file "${CERT_DIR}/ca.crt" \
      -keystore "${CERT_DIR}/truststore.p12" \
      -storetype PKCS12 \
      -storepass:env TRUSTSTORE_PASS >/dev/null
  elif openssl pkcs12 -help 2>&1 | grep -q -- '-jdktrust'; then
    openssl pkcs12 -export -nokeys -jdktrust anyExtendedKeyUsage \
      -in "${CERT_DIR}/ca.crt" \
      -out "${CERT_DIR}/truststore.p12" \
      -passout "env:TRUSTSTORE_PASS"
  elif command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    docker run --rm --user 0:0 --entrypoint keytool \
      -v "${CERT_DIR}:/certs" \
      -e TRUSTSTORE_PASS="${TRUSTSTORE_PASS}" \
      provectuslabs/kafka-ui:v0.7.2 \
      -importcert -noprompt -trustcacerts \
      -alias portal-b2b-ca \
      -file /certs/ca.crt \
      -keystore /certs/truststore.p12 \
      -storetype PKCS12 \
      -storepass:env TRUSTSTORE_PASS >/dev/null
  else
    echo "    [AVISO] keytool e openssl -jdktrust indisponíveis; usando fallback openssl pkcs12 padrão." >&2
    openssl pkcs12 -export -nokeys \
      -in "${CERT_DIR}/ca.crt" \
      -out "${CERT_DIR}/truststore.p12" \
      -passout "env:TRUSTSTORE_PASS"
  fi
  if [[ ! -s "${CERT_DIR}/truststore.p12" ]]; then
    echo "ERRO: Falha ao gerar ${CERT_DIR}/truststore.p12." >&2
    exit 1
  fi
  chmod 644 "${CERT_DIR}/truststore.p12"
}

echo "==> [2/4] Preparando certificados TLS em ${CERT_DIR} (RNF-20)..."
mkdir -p "${CERT_DIR}"
if [[ ! -f "${CERT_DIR}/ca.crt" || ! -f "${CERT_DIR}/node.crt" || ! -f "${CERT_DIR}/node.key" ]]; then
  echo "    Gerando CA + certificado SAN para ${MSG_IP}, ${APP1_IP}, ${APP2_IP}..."
  openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "${CERT_DIR}/ca.key" \
    -out "${CERT_DIR}/ca.crt" \
    -days 365 \
    -subj "/CN=Portal-B2B-${ENVIRONMENT}-Redpanda-CA/O=Portal B2B" 2>/dev/null

  cat > "${CERT_DIR}/san.cnf" <<EOF
[req]
distinguished_name = req_distinguished_name
req_extensions = v3_req
prompt = no

[req_distinguished_name]
CN = redpanda.${ENVIRONMENT}.internal
O = Portal B2B

[v3_req]
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth, clientAuth
subjectAltName = @alt_names

[alt_names]
DNS.1 = localhost
IP.1 = 127.0.0.1
IP.2 = ${MSG_IP}
IP.3 = ${APP1_IP}
IP.4 = ${APP2_IP}
EOF

  openssl req -newkey rsa:2048 -nodes \
    -keyout "${CERT_DIR}/node.key" \
    -out "${CERT_DIR}/node.csr" \
    -config "${CERT_DIR}/san.cnf" 2>/dev/null

  openssl x509 -req \
    -in "${CERT_DIR}/node.csr" \
    -CA "${CERT_DIR}/ca.crt" \
    -CAkey "${CERT_DIR}/ca.key" \
    -CAcreateserial \
    -out "${CERT_DIR}/node.crt" \
    -days 365 \
    -extensions v3_req \
    -extfile "${CERT_DIR}/san.cnf" 2>/dev/null

  # Truststore PKCS12 compatível com JVM (Kafka UI) — senha exclusivamente via Secrets Manager (RFI-14)
  generate_truststore_p12

  rm -f "${CERT_DIR}/node.csr" "${CERT_DIR}/san.cnf" "${CERT_DIR}/ca.srl"
  chmod 600 "${CERT_DIR}/ca.key"
  chmod 644 "${CERT_DIR}/ca.crt" "${CERT_DIR}/node.crt"
  if [[ "$(id -u)" == "0" ]]; then
    chown 101:101 "${CERT_DIR}/node.key"
    chmod 600 "${CERT_DIR}/node.key"
  else
    chmod 640 "${CERT_DIR}/node.key"
  fi
  echo "    IMPORTANTE: copie ${CERT_DIR}/{ca.crt,node.crt,node.key,truststore.p12} da EC2 msg para app1 e app2 para compartilharem a mesma CA."
else
  # Garante permissões seguras e legíveis para o usuário não-root redpanda (UID 101) e truststore PKCS12
  chmod 644 "${CERT_DIR}/ca.crt" "${CERT_DIR}/node.crt"
  if [[ "$(id -u)" == "0" ]]; then
    chown 101:101 "${CERT_DIR}/node.key"
    chmod 600 "${CERT_DIR}/node.key"
  else
    chmod 640 "${CERT_DIR}/node.key"
  fi
  if [[ ! -f "${CERT_DIR}/truststore.p12" ]]; then
    generate_truststore_p12
  fi
fi

echo "==> [3/4] Inicializando broker Redpanda no nó '${ROLE}'..."
CFG_DIR="/opt/portal-b2b/certs/redpanda-cfg"
mkdir -p "${CFG_DIR}"

write_redpanda_yaml() {
  local node_id="$1"
  local my_ip="$2"
  local is_seed="$3"
  local seeds_block="  seed_servers: []"
  local kafka_api_block=""
  local adv_kafka_block=""
  local sr_block=""
  if [[ "${is_seed}" != "true" ]]; then
    seeds_block=$(cat <<SEEDS
  seed_servers:
    - host:
        address: ${MSG_IP}
        port: 33145
SEEDS
)
    kafka_api_block=$(cat <<KAPI
  kafka_api:
    - address: 0.0.0.0
      port: 19092
      name: external
      authentication_method: sasl
KAPI
)
    adv_kafka_block=$(cat <<AKAPI
  advertised_kafka_api:
    - address: ${my_ip}
      port: 19092
      name: external
AKAPI
)
  else
    kafka_api_block=$(cat <<KAPI
  kafka_api:
    - address: 127.0.0.1
      port: 9092
      name: internal
      authentication_method: sasl
    - address: 0.0.0.0
      port: 19092
      name: external
      authentication_method: sasl
KAPI
)
    adv_kafka_block=$(cat <<AKAPI
  advertised_kafka_api:
    - address: 127.0.0.1
      port: 9092
      name: internal
    - address: ${my_ip}
      port: 19092
      name: external
AKAPI
)
    sr_block=$(cat <<SR
schema_registry:
  schema_registry_api:
    - address: 0.0.0.0
      port: 18081
schema_registry_client:
  brokers:
    - address: ${my_ip}
      port: 19092
  broker_tls:
    enabled: true
    truststore_file: /etc/redpanda/certs/ca.crt
SR
)
  fi

  cat > "${CFG_DIR}/redpanda.yaml" <<YAML
redpanda:
  data_directory: /var/lib/redpanda/data
  empty_seed_starts_cluster: false
${seeds_block}
  node_id: ${node_id}
  rpc_server:
    address: 0.0.0.0
    port: 33145
  advertised_rpc_api:
    address: ${my_ip}
    port: 33145
${kafka_api_block}
${adv_kafka_block}
  kafka_api_tls:
    - name: external
      enabled: true
      cert_file: /etc/redpanda/certs/node.crt
      key_file: /etc/redpanda/certs/node.key
      truststore_file: /etc/redpanda/certs/ca.crt
      require_client_auth: false
  admin:
    - address: 0.0.0.0
      port: 9644
  enable_sasl: true
  superusers:
    - ${RP_USER}
  developer_mode: true
${sr_block}
rpk:
  overprovisioned: true
YAML
  if [[ "$(id -u)" == "0" ]]; then
    chown -R 101:101 "${CFG_DIR}"
  fi
  chmod 755 "${CFG_DIR}"
  chmod 644 "${CFG_DIR}/redpanda.yaml"
}

if [[ "${ROLE}" == "msg" ]]; then
  write_redpanda_yaml 2 "${MSG_IP}" "true"
  docker rm -f redpanda-rp2 portal-b2b-redpanda 2>/dev/null || true
  docker run -d \
    --name redpanda-rp2 \
    --restart unless-stopped \
    --health-cmd="curl -fsS http://127.0.0.1:9644/v1/status/ready || exit 1" \
    --health-interval=15s \
    --health-timeout=5s \
    --health-retries=5 \
    --health-start-period=25s \
    -p 19092:19092 \
    -p 18081:18081 \
    -p 33145:33145 \
    -p 127.0.0.1:9644:9644 \
    -v /opt/redpanda/data:/var/lib/redpanda/data \
    -v "${CERT_DIR}:/etc/redpanda/certs:ro" \
    -v "${CFG_DIR}:/etc/redpanda" \
    docker.redpanda.com/redpandadata/redpanda:v24.1.8 \
    redpanda start \
      --mode=dev-container \
      --smp=1 \
      --memory=1G

  echo "    Aguardando Admin API do Redpanda rp-2 ficar pronta..."
  for _ in $(seq 1 25); do
    if docker exec redpanda-rp2 curl -fsS http://127.0.0.1:9644/v1/status/ready >/dev/null 2>&1; then
      break
    fi
    sleep 2
  done

  docker exec redpanda-rp2 rpk cluster config set enable_sasl true --api-urls http://127.0.0.1:9644 >/dev/null 2>&1 || true
  docker exec redpanda-rp2 rpk cluster config set superusers "[\"${RP_USER}\"]" --api-urls http://127.0.0.1:9644 >/dev/null 2>&1 || true

  docker exec redpanda-rp2 rpk security user create "${RP_USER}" \
    --password "${RP_PASS}" \
    --mechanism scram-sha-256 \
    --api-urls http://127.0.0.1:9644 2>/dev/null || true

  # Provisiona usuários SASL/SCRAM-SHA-256 dedicados por serviço (svc_*) e respectivas ACLs (RNF-20)
  SVC_USERS=$(echo "${RP_JSON}" | jq -r '.users // {} | keys[]')
  if [[ -n "${SVC_USERS}" ]]; then
    echo "    Provisionando usuários SASL/SCRAM-SHA-256 por serviço e ACLs..."
    while IFS= read -r svc_user; do
      [[ -z "${svc_user}" ]] && continue
      svc_pass=$(echo "${RP_JSON}" | jq -r --arg u "${svc_user}" '.users[$u] // ""')
      [[ -z "${svc_pass}" ]] && continue
      docker exec redpanda-rp2 rpk security user create "${svc_user}" \
        --password "${svc_pass}" \
        --mechanism scram-sha-256 \
        --api-urls http://127.0.0.1:9644 2>/dev/null || {
        docker exec redpanda-rp2 rpk security user delete "${svc_user}" \
          --api-urls http://127.0.0.1:9644 2>/dev/null || true
        docker exec redpanda-rp2 rpk security user create "${svc_user}" \
          --password "${svc_pass}" \
          --mechanism scram-sha-256 \
          --api-urls http://127.0.0.1:9644
      }
      docker exec redpanda-rp2 rpk acl create \
        --allow-principal "User:${svc_user}" \
        --operation all \
        --topic '*' \
        --group '*' \
        --brokers "${MSG_IP}:19092" \
        --tls-enabled \
        --tls-truststore /etc/redpanda/certs/ca.crt \
        --user "${RP_USER}" \
        --password "${RP_PASS}" \
        --sasl-mechanism SCRAM-SHA-256 >/dev/null || echo "      [AVISO] Falha ao aplicar ACL topic/group para '${svc_user}'." >&2
      docker exec redpanda-rp2 rpk acl create \
        --allow-principal "User:${svc_user}" \
        --operation describe,idempotent_write \
        --cluster \
        --brokers "${MSG_IP}:19092" \
        --tls-enabled \
        --tls-truststore /etc/redpanda/certs/ca.crt \
        --user "${RP_USER}" \
        --password "${RP_PASS}" \
        --sasl-mechanism SCRAM-SHA-256 >/dev/null || echo "      [AVISO] Falha ao aplicar ACL cluster para '${svc_user}'." >&2
      echo "      - Usuário '${svc_user}' (SCRAM-SHA-256) e ACLs configurados."
    done <<< "${SVC_USERS}"
  fi

else
  NODE_ID=0
  MY_IP="${APP1_IP}"
  if [[ "${ROLE}" == "app2" ]]; then
    NODE_ID=1
    MY_IP="${APP2_IP}"
  fi

  ENV_FILE="/opt/portal-b2b/.env"
  if [[ ! -f "${ENV_FILE}" ]]; then
    echo "ERRO: ${ENV_FILE} não encontrado. Execute aws-sync-env.sh primeiro." >&2
    exit 1
  fi

  # Atualiza variáveis de cluster 2+1 no .env da EC2 app1/app2
  upsert_env() {
    local k="$1" v="$2"
    if grep -q "^${k}=" "${ENV_FILE}"; then
      sed -i "s|^${k}=.*|${k}=${v}|" "${ENV_FILE}"
    else
      echo "${k}=${v}" >> "${ENV_FILE}"
    fi
  }

  BROKERS_LIST="${APP1_IP}:19092,${APP2_IP}:19092,${MSG_IP}:19092"
  upsert_env "NODE_NAME" "${ROLE}"
  upsert_env "NODE_PRIVATE_IP" "${MY_IP}"
  upsert_env "REDPANDA_NODE_ID" "${NODE_ID}"
  upsert_env "COMPOSE_PROFILES" "redpanda-cluster"
  upsert_env "KAFKA_BOOTSTRAP_SERVERS" "${BROKERS_LIST}"
  upsert_env "KAFKA_BOOTSTRAP" "${BROKERS_LIST}"
  upsert_env "KAFKA_SECURITY_PROTOCOL" "SASL_SSL"
  upsert_env "KAFKA_SASL_MECHANISM" "SCRAM-SHA-256"
  upsert_env "KAFKA_SSL_CAFILE" "/etc/portal-certs/ca.crt"
  upsert_env "REDPANDA_ENABLE_SASL" "true"
  upsert_env "REDPANDA_SUPERUSER" "${RP_USER}"
  upsert_env "REDPANDA_SUPERUSER_PASSWORD" "${RP_PASS}"

  for pair in \
    "svc_usuarios:SVC_USUARIOS" \
    "svc_produtos:SVC_PRODUTOS" \
    "svc_fornecimentos:SVC_FORNECIMENTOS" \
    "svc_demanda:SVC_DEMANDA" \
    "svc_mercado:SVC_MERCADO" \
    "svc_negociacao:SVC_NEGOCIACAO" \
    "svc_pedidos:SVC_PEDIDOS" \
    "svc_logistica:SVC_LOGISTICA" \
    "svc_transportadoras:SVC_TRANSPORTADORAS"; do
    svc_key="${pair%%:*}"
    env_suffix="${pair##*:}"
    svc_pass=$(echo "${RP_JSON}" | jq -r --arg u "${svc_key}" '.users[$u] // ""')
    if [[ -n "${svc_pass}" ]]; then
      upsert_env "KAFKA_USER_${env_suffix}" "${svc_key}"
      upsert_env "KAFKA_PASS_${env_suffix}" "${svc_pass}"
    fi
  done

  write_redpanda_yaml "${NODE_ID}" "${MY_IP}" "false"

  cd /opt/portal-b2b
  docker compose -f docker-compose.aws.yml --profile redpanda-cluster --env-file .env --env-file .env.tags up -d redpanda-node
fi

echo "==> [4/4] Nó Redpanda '${ROLE}' configurado! Verifique o quórum de 3 brokers com:"
echo "    rpk cluster info --brokers ${MSG_IP}:19092 --tls-enabled --tls-truststore ${CERT_DIR}/ca.crt --user ${RP_USER} --password '***' --sasl-mechanism SCRAM-SHA-256"
