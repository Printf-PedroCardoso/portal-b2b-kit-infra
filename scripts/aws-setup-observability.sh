#!/usr/bin/env bash
# ==============================================================================
# Setup idempotente de observabilidade nas EC2 JA EXISTENTES via AWS SSM (RNF-30, RNF-33)
# Nao recria instancias nem interrompe containers em execucao.
#
# Uso (executar como root ou com sudo na EC2):
#   sudo ./scripts/aws-setup-observability.sh <role: app|msg> [environment] [aws_region]
#
# Exemplos:
#   sudo ./scripts/aws-setup-observability.sh app integracao us-east-2
#   sudo ./scripts/aws-setup-observability.sh msg integracao us-east-2
# ==============================================================================

set -euo pipefail

ROLE="${1:?Informe o papel da instancia: app ou msg}"
ENVIRONMENT="${2:-integracao}"
AWS_REGION="${3:-us-east-2}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

if [[ "${ROLE}" != "app" && "${ROLE}" != "msg" ]]; then
  echo "[ERRO] Papel invalido '${ROLE}'. Use 'app' ou 'msg'." >&2
  exit 1
fi

echo "==> [1/3] Instalando/verificando Amazon CloudWatch Agent..."
if ! dpkg -s amazon-cloudwatch-agent >/dev/null 2>&1; then
  ARCH="$(dpkg --print-architecture)"
  CW_DEB="/tmp/amazon-cloudwatch-agent.deb"
  curl -fsSL "https://amazoncloudwatch-agent.s3.amazonaws.com/ubuntu/${ARCH}/latest/amazon-cloudwatch-agent.deb" -o "${CW_DEB}"
  dpkg -i -E "${CW_DEB}"
  rm -f "${CW_DEB}"
else
  echo "    amazon-cloudwatch-agent ja instalado."
fi

echo "==> [2/3] Aplicando configuracao do CloudWatch Agent (namespace PortalB2B/${ENVIRONMENT})..."
CW_CONFIG_DEST="/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json"
mkdir -p "$(dirname "${CW_CONFIG_DEST}")"

if [[ -f "${REPO_ROOT}/observabilidade/cloudwatch-agent-config.json" ]]; then
  sed "s/__ENVIRONMENT__/${ENVIRONMENT}/g" \
    "${REPO_ROOT}/observabilidade/cloudwatch-agent-config.json" > "${CW_CONFIG_DEST}"
else
  cat > "${CW_CONFIG_DEST}" <<EOF
{
  "agent": {
    "metrics_collection_interval": 60,
    "run_as_user": "root"
  },
  "metrics": {
    "namespace": "PortalB2B/${ENVIRONMENT}",
    "append_dimensions": {
      "InstanceId": "\${aws:InstanceId}"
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
EOF
fi

/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl \
  -a fetch-config \
  -m ec2 \
  -s \
  -c "file:${CW_CONFIG_DEST}"

systemctl enable amazon-cloudwatch-agent

if [[ "${ROLE}" == "msg" ]]; then
  echo "==> [3/3] Configurando systemd timer de ConsumerLag do Redpanda (RNF-33)..."
  install -m 0755 "${SCRIPT_DIR}/aws-publish-kafka-lag.sh" /usr/local/bin/aws-publish-kafka-lag.sh

  cat > /etc/systemd/system/portal-b2b-kafka-lag.service <<EOF
[Unit]
Description=Publica ConsumerLag do Redpanda no Amazon CloudWatch (RNF-33)
After=network-online.target docker.service
Wants=network-online.target

[Service]
Type=oneshot
Environment=ENVIRONMENT=${ENVIRONMENT}
Environment=AWS_REGION=${AWS_REGION}
Environment=KAFKA_BROKERS=localhost:19092
ExecStart=/usr/local/bin/aws-publish-kafka-lag.sh
EOF

  cat > /etc/systemd/system/portal-b2b-kafka-lag.timer <<EOF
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
  systemctl start portal-b2b-kafka-lag.service || true
  echo "    Timer portal-b2b-kafka-lag.timer ativo."
else
  echo "==> [3/3] Papel 'app': timer de ConsumerLag nao aplicavel (somente na EC2 msg)."
fi

echo "==> Observabilidade configurada com sucesso na EC2 (${ROLE} / ${ENVIRONMENT} / ${AWS_REGION})!"
