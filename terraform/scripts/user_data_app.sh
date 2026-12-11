#!/usr/bin/env bash
# ==============================================================================
# Script de Bootstrap (user_data) - Instâncias de Aplicação (app1 / app2)
# Atende ao requisito INF-12: Docker, Docker Compose, Git, AWS CLI, psql,
# chrony (NTP) e unattended-upgrades.
# ==============================================================================

set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

echo "==> [1/8] Atualizando repositórios e sistema operacional..."
apt-get update -y
apt-get upgrade -y

echo "==> [2/8] Instalando utilitários essenciais, Git, chrony e unattended-upgrades..."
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

# Configura e ativa o chrony (NTP)
systemctl enable chrony
systemctl restart chrony

# Ativa atualizações automáticas de segurança
systemctl enable unattended-upgrades
systemctl restart unattended-upgrades

echo "==> [3/8] Instalando AWS CLI v2 oficial..."
if ! command -v aws &> /dev/null; then
  curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o "/tmp/awscliv2.zip"
  unzip -q /tmp/awscliv2.zip -d /tmp
  /tmp/aws/install --update
  rm -rf /tmp/aws /tmp/awscliv2.zip
fi

echo "==> [4/8] Instalando Docker Engine e Docker Compose Plugin..."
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

# Adiciona o usuário padrão 'ubuntu' ao grupo docker para execução sem root
usermod -aG docker ubuntu

echo "==> [5/8] Configurando diretórios da aplicação e permissões..."
mkdir -p /opt/portal-b2b/{apps,config,logs,certs/redpanda}
chown -R ubuntu:ubuntu /opt/portal-b2b

echo "==> [6/8] Configurando log driver awslogs no daemon do Docker (RNF-29, RNF-36)..."
cat <<EOF > /etc/docker/daemon.json
{
  "log-driver": "awslogs",
  "log-opts": {
    "awslogs-region": "${aws_region}",
    "awslogs-group": "/aws/ec2/${project_name}/${environment}/apps",
    "awslogs-create-group": "false"
  }
}
EOF
systemctl restart docker

echo "==> [7/8] Instalando e configurando Amazon CloudWatch Agent (RNF-30)..."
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

echo "==> [8/8] Bootstrap concluído com sucesso (${project_name}/${environment}/${aws_region}) em $(date -u)!"
