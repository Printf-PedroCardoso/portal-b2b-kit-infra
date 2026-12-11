#!/usr/bin/env bash
# ==============================================================================
# Script de Bootstrap (user_data) - Instância de Mensageria (Redpanda rp-2)
# Atende aos requisitos INF-05 e INF-12: Docker, Docker Compose, Git, AWS CLI,
# psql, chrony (NTP) e unattended-upgrades.
# ==============================================================================

set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

echo "==> [1/9] Atualizando repositórios e sistema operacional..."
apt-get update -y
apt-get upgrade -y

echo "==> [2/9] Instalando dependências, chrony e unattended-upgrades..."
apt-get install -y \
  apt-transport-https \
  ca-certificates \
  curl \
  gnupg \
  lsb-release \
  git \
  chrony \
  unattended-upgrades \
  postgresql-client \
  jq \
  unzip

# NTP e Segurança
systemctl enable chrony
systemctl restart chrony
systemctl enable unattended-upgrades
systemctl restart unattended-upgrades

echo "==> [3/9] Instalando AWS CLI v2..."
if ! command -v aws &> /dev/null; then
  curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o "/tmp/awscliv2.zip"
  unzip -q /tmp/awscliv2.zip -d /tmp
  /tmp/aws/install --update
  rm -rf /tmp/aws /tmp/awscliv2.zip
fi

echo "==> [4/9] Instalando Docker Engine..."
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
chmod a+r /etc/apt/keyrings/docker.gpg

echo \
  "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu \
  $(lsb_release -cs) stable" | tee /etc/apt/sources.list.d/docker.list > /dev/null

apt-get update -y
apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

systemctl enable docker
systemctl start docker
usermod -aG docker ubuntu

echo "==> [5/9] Instalando utilitário rpk (Redpanda CLI) oficial..."
curl -fsSL https://packages.redpanda.com/redpanda/install.sh | bash || true
apt-get install -y redpanda-rpk || true

echo "==> [6/9] Ajustando otimizações de kernel para Redpanda e Redis..."
sysctl -w vm.max_map_count=262144 || true
sysctl -w fs.file-max=500000 || true
sysctl -w vm.overcommit_memory=1 || true
echo "vm.max_map_count=262144" >> /etc/sysctl.conf
echo "fs.file-max=500000" >> /etc/sysctl.conf
echo "vm.overcommit_memory=1" >> /etc/sysctl.conf

mkdir -p /opt/redpanda/data /opt/redis/data
chown -R ubuntu:ubuntu /opt/redpanda /opt/redis

echo "==> [7/9] Configurando log driver awslogs no Docker para Redpanda (RNF-29, RNF-36)..."
cat <<EOF > /etc/docker/daemon.json
{
  "log-driver": "awslogs",
  "log-opts": {
    "awslogs-region": "${aws_region}",
    "awslogs-group": "/aws/ec2/${project_name}/${environment}/redpanda",
    "awslogs-create-group": "false"
  }
}
EOF
systemctl restart docker

echo "==> [8/9] Instalando e configurando Amazon CloudWatch Agent (RNF-30)..."
ARCH="$(dpkg --print-architecture)"
curl -fsSL "https://amazoncloudwatch-agent.s3.amazonaws.com/ubuntu/$${ARCH}/latest/amazon-cloudwatch-agent.deb" -o /tmp/amazon-cloudwatch-agent.deb
dpkg -i -E /tmp/amazon-cloudwatch-agent.deb
rm -f /tmp/amazon-cloudwatch-agent.deb

mkdir -p /opt/aws/amazon-cloudwatch-agent/etc
cat <<'CWEOF' > /opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json
{
  "agent": {
    "metrics_collection_interval": 60,
    "run_as_user": "root"
  },
  "metrics": {
    "namespace": "PortalB2B/${environment}",
    "append_dimensions": {
      "InstanceId": "$${aws:InstanceId}"
    },
    "aggregation_dimensions": [
      ["InstanceId"],
      ["InstanceId", "path"]
    ],
    "metrics_collected": {
      "cpu": {
        "measurement": ["cpu_usage_idle", "cpu_usage_iowait", "cpu_usage_user", "cpu_usage_system"],
        "metrics_collection_interval": 60,
        "totalcpu": true
      },
      "mem": {
        "measurement": ["mem_used_percent", "mem_available_percent"],
        "metrics_collection_interval": 60
      },
      "disk": {
        "measurement": ["disk_used_percent", "disk_free"],
        "metrics_collection_interval": 60,
        "resources": ["/"],
        "ignore_file_system_types": ["sysfs", "devtmpfs", "tmpfs", "overlay"]
      },
      "net": {
        "measurement": ["bytes_sent", "bytes_recv", "err_in", "err_out"],
        "metrics_collection_interval": 60,
        "resources": ["ens5", "eth0"]
      }
    }
  }
}
CWEOF

/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl \
  -a fetch-config \
  -m ec2 \
  -s \
  -c file:/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json
systemctl enable amazon-cloudwatch-agent

echo "==> [9/9] Configurando systemd timer para publicacao de ConsumerLag do Redpanda (RNF-33)..."
cat <<'LAGEOF' > /usr/local/bin/aws-publish-kafka-lag.sh
#!/usr/bin/env bash
set -euo pipefail
ENVIRONMENT="$${ENVIRONMENT:-${environment}}"
AWS_REGION="$${AWS_REGION:-${aws_region}}"
KAFKA_BROKERS="$${KAFKA_BROKERS:-localhost:19092}"
KAFKA_SSL_CAFILE="$${KAFKA_SSL_CAFILE:-/opt/portal-b2b/certs/redpanda/ca.crt}"
NAMESPACE="PortalB2B/$${ENVIRONMENT}"
PROJECT_NAME="${project_name}"

if [[ -z "$${KAFKA_SECURITY_PROTOCOL:-}" ]]; then
  if [[ -f "$${KAFKA_SSL_CAFILE}" ]]; then
    KAFKA_SECURITY_PROTOCOL="SASL_SSL"
  else
    KAFKA_SECURITY_PROTOCOL="PLAINTEXT"
  fi
fi

RP_USER="$${REDPANDA_SUPERUSER:-}"
RP_PASS="$${REDPANDA_SUPERUSER_PASSWORD:-}"

if [[ "$${KAFKA_SECURITY_PROTOCOL}" == "SASL_SSL" || "$${KAFKA_SECURITY_PROTOCOL}" == "SASL_PLAINTEXT" ]]; then
  if [[ -z "$${RP_USER}" || -z "$${RP_PASS}" ]]; then
    RP_JSON=$(aws secretsmanager get-secret-value \
      --region "$${AWS_REGION}" \
      --secret-id "$${PROJECT_NAME}/$${ENVIRONMENT}/redpanda" \
      --query SecretString --output text 2>/dev/null || echo '{}')
    RP_USER="$${RP_USER:-$(echo "$${RP_JSON}" | jq -r '.super_user // "admin"')}"
    RP_PASS="$${RP_PASS:-$(echo "$${RP_JSON}" | jq -r '.super_password // ""')}"
  fi
fi

build_rpk_auth_flags() {
  local ca_path="$1"
  local -a flags=()
  if [[ "$${KAFKA_SECURITY_PROTOCOL}" == "SASL_SSL" || "$${KAFKA_SECURITY_PROTOCOL}" == "SSL" ]]; then
    flags+=(--tls-enabled)
    if [[ -n "$${ca_path}" ]]; then
      flags+=(--tls-truststore "$${ca_path}")
    fi
  fi
  if [[ "$${KAFKA_SECURITY_PROTOCOL}" == "SASL_SSL" || "$${KAFKA_SECURITY_PROTOCOL}" == "SASL_PLAINTEXT" ]]; then
    if [[ -n "$${RP_PASS}" ]]; then
      flags+=(--user "$${RP_USER}" --password "$${RP_PASS}" --sasl-mechanism SCRAM-SHA-256)
    fi
  fi
  if (( $${#flags[@]} > 0 )); then
    printf '%s\n' "$${flags[@]}"
  fi
}

run_rpk() {
  local -a extra_flags=()
  if command -v rpk >/dev/null 2>&1; then
    mapfile -t extra_flags < <(build_rpk_auth_flags "$${KAFKA_SSL_CAFILE}")
    rpk "$@" --brokers "$${KAFKA_BROKERS}" $${extra_flags[@]+"$${extra_flags[@]}"}
  else
    local container
    container=$(docker ps --format '{{.Names}}' | grep -E 'redpanda|rp-2' | head -n1 || true)
    if [[ -n "$${container}" ]]; then
      mapfile -t extra_flags < <(build_rpk_auth_flags "/etc/redpanda/certs/ca.crt")
      docker exec "$${container}" rpk "$@" --brokers "$${KAFKA_BROKERS}" $${extra_flags[@]+"$${extra_flags[@]}"}
    fi
  fi
}

GROUPS=""
GROUPS=$(run_rpk group list 2>/dev/null | awk 'NR>1 && $2 != "" {print $2}' | sort -u) || true
MAX_LAG=0

if [[ -n "$${GROUPS}" ]]; then
  while IFS= read -r group; do
    [[ -z "$${group}" ]] && continue
    GROUP_LAG=$(run_rpk group describe "$${group}" 2>/dev/null | awk '
      /^TOPIC[[:space:]]+PARTITION/ { in_table=1; next }
      in_table && NF >= 5 && $5 ~ /^[0-9]+$/ { sum += $5 }
      END { print sum + 0 }
    ')
    GROUP_LAG="$${GROUP_LAG:-0}"
    aws cloudwatch put-metric-data \
      --region "$${AWS_REGION}" \
      --namespace "$${NAMESPACE}" \
      --metric-name "ConsumerLag" \
      --dimensions "Name=ConsumerGroup,Value=$${group}" \
      --unit "Count" \
      --value "$${GROUP_LAG}"
    if (( GROUP_LAG > MAX_LAG )); then
      MAX_LAG="$${GROUP_LAG}"
    fi
  done <<< "$${GROUPS}"
fi

aws cloudwatch put-metric-data \
  --region "$${AWS_REGION}" \
  --namespace "$${NAMESPACE}" \
  --metric-name "ConsumerLag" \
  --unit "Count" \
  --value "$${MAX_LAG}"
LAGEOF
chmod 0755 /usr/local/bin/aws-publish-kafka-lag.sh

cat <<EOF > /etc/systemd/system/portal-b2b-kafka-lag.service
[Unit]
Description=Publica ConsumerLag do Redpanda no Amazon CloudWatch (RNF-33)
After=network-online.target docker.service
Wants=network-online.target

[Service]
Type=oneshot
Environment=ENVIRONMENT=${environment}
Environment=AWS_REGION=${aws_region}
Environment=KAFKA_BROKERS=localhost:19092
ExecStart=/usr/local/bin/aws-publish-kafka-lag.sh
EOF

cat <<EOF > /etc/systemd/system/portal-b2b-kafka-lag.timer
[Unit]
Description=Executa publicacao de ConsumerLag do Redpanda a cada 60s (RNF-33)

[Timer]
OnBootSec=30s
OnUnitActiveSec=60s
AccuracySec=5s
Persistent=true

[Install]
WantedBy=timers.target
EOF

systemctl daemon-reload
systemctl enable --now portal-b2b-kafka-lag.timer

echo "==> Bootstrap de mensageria concluído com sucesso (${project_name}/${environment}/${aws_region}) em $(date -u)!"
