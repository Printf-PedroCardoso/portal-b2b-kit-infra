#!/usr/bin/env bash
# ==============================================================================
# Gera certificados TLS autoassinados (CA + Brokers Redpanda) para a PoC Local
# Atende a RNF-20 (criptografia em trânsito Redpanda TLS + SASL/SCRAM-SHA-256)
# Os arquivos gerados em ./certs/ estão no .gitignore (CA-07).
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
CERT_DIR="${REPO_ROOT}/certs/redpanda"
FORCE="${1:-}"

if [[ -f "${REPO_ROOT}/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source <(grep -E '^(KAFKA_TRUSTSTORE_PASSWORD|REDPANDA_SUPERUSER_PASSWORD)=' "${REPO_ROOT}/.env" | sed 's/\r$//')
  set +a
fi

export TRUSTSTORE_PASS="${KAFKA_TRUSTSTORE_PASSWORD:-${REDPANDA_SUPERUSER_PASSWORD:-}}"
if [[ -z "${TRUSTSTORE_PASS}" ]]; then
  echo "ERRO: Defina KAFKA_TRUSTSTORE_PASSWORD (ou REDPANDA_SUPERUSER_PASSWORD) no .env antes de gerar certificados (RFI-14)." >&2
  exit 1
fi

if [[ -f "${CERT_DIR}/ca.crt" && -f "${CERT_DIR}/node.crt" && -f "${CERT_DIR}/node.key" && "${FORCE}" != "--force" ]]; then
  echo "==> Certificados TLS locais do Redpanda já existem em ${CERT_DIR} (use --force para regerar)."
  exit 0
fi

mkdir -p "${CERT_DIR}"

echo "==> Gerando CA local e certificado TLS para cluster Redpanda (rp-0, rp-1, rp-2, localhost)..."

# 1. CA raiz local
openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "${CERT_DIR}/ca.key" \
  -out "${CERT_DIR}/ca.crt" \
  -days 365 \
  -subj "/CN=Portal-B2B-Local-CA/O=Portal B2B Infra" 2>/dev/null

# 2. Configuração SAN para todos os brokers locais e loopback
cat > "${CERT_DIR}/san.cnf" <<'EOF'
[req]
distinguished_name = req_distinguished_name
req_extensions = v3_req
prompt = no

[req_distinguished_name]
CN = rp-0
O = Portal B2B Infra

[v3_req]
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth, clientAuth
subjectAltName = @alt_names

[alt_names]
DNS.1 = rp-0
DNS.2 = rp-1
DNS.3 = rp-2
DNS.4 = redpanda
DNS.5 = localhost
IP.1 = 127.0.0.1
EOF

# 3. Chave e CSR do servidor Redpanda
openssl req -newkey rsa:2048 -nodes \
  -keyout "${CERT_DIR}/node.key" \
  -out "${CERT_DIR}/node.csr" \
  -config "${CERT_DIR}/san.cnf" 2>/dev/null

# 4. Assina com a CA local
openssl x509 -req \
  -in "${CERT_DIR}/node.csr" \
  -CA "${CERT_DIR}/ca.crt" \
  -CAkey "${CERT_DIR}/ca.key" \
  -CAcreateserial \
  -out "${CERT_DIR}/node.crt" \
  -days 365 \
  -extensions v3_req \
  -extfile "${CERT_DIR}/san.cnf" 2>/dev/null

# 5. Truststore PKCS12 compatível com JVM (Kafka UI) — senha exclusivamente via env (RFI-14)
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
  echo "ERRO: Falha ao gerar truststore PKCS12 em ${CERT_DIR}/truststore.p12." >&2
  exit 1
fi

rm -f "${CERT_DIR}/node.csr" "${CERT_DIR}/san.cnf" "${CERT_DIR}/ca.srl"
chmod 644 "${CERT_DIR}/ca.crt" "${CERT_DIR}/node.crt" "${CERT_DIR}/node.key"
[[ -f "${CERT_DIR}/truststore.p12" ]] && chmod 644 "${CERT_DIR}/truststore.p12"

echo "==> Certificados TLS gerados com sucesso em ${CERT_DIR}!"
