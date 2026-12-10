# 02. INFRAESTRUTURA COMO CÓDIGO (IaC) — TERRAFORM AWS

Este diretório contém a especificação completa e modularizada da infraestrutura de nuvem AWS para o **Portal B2B Distribuído**, atendendo aos requisitos de conformidade `INF-01` a `INF-12`, `RES-01` a `RES-11` e `RNF-01` a `RNF-43`.

---

## 1. Estrutura de Diretórios (11 Módulos)

```text
terraform/
├── README.md                      # Este guia de referência e execução
├── scripts/
│   ├── user_data_app.sh           # Bootstrap das VMs de aplicação (Docker awslogs, CW Agent, psql, chrony — INF-12)
│   └── user_data_msg.sh           # Bootstrap da VM de mensageria, Redis, rpk, CW Agent e timer Kafka Lag (INF-05, INF-12)
├── modules/                       # 11 módulos reutilizáveis e desacoplados
│   ├── network/                   # VPC 10.0.0.0/16, 7 Subnets Multi-AZ (2 pub, 2 app, 1 msg, 2 db), IGW, NAT GW (INF-01)
│   ├── security/                  # 4 SGs sem porta 22, IAM EC2 menor privilégio e usuário CI/CD ci-deployer (ci_cd.tf — INF-02, INF-07, INF-08)
│   ├── compute_app/               # 2x EC2 t3.large Ubuntu 22.04 ativo-ativo, IMDSv2, gp3 50 GB KMS (INF-04)
│   ├── compute_msg/               # 1x EC2 t3.large Redpanda rp-2 + Redis compartilhado (INF-05)
│   ├── rds/                       # Amazon RDS PostgreSQL 17 (parameter group postgres17, rds.force_ssl=1 — INF-06, RNF-38)
│   ├── alb/                       # ALB público, health check /health/ready, TLS ACM, Route 53 opcional e AWS WAFv2 (INF-03, RNF-16, RNF-22)
│   ├── secrets/                   # 5 segredos no AWS Secrets Manager (database, auth-jwt, redpanda, redis, usuarios-email) + rotação RDS opcional (RES-13, RNF-19, RNF-25)
│   ├── observability/             # KMS + 2 CloudWatch Log Groups 30d, SNS, 3 Alarms e Dashboard 12 widgets (RNF-29..36)
│   ├── ecr/                       # 18 repositórios ECR com scan_on_push, IMMUTABLE e lifecycle 30 imagens (INF-09)
│   ├── budgets/                   # Alerta de orçamento US$ 500/mês (80% real e 100% projetado — INF-10, RES-03)
│   └── scheduler/                 # AWS EventBridge Scheduler para stop/start automático de EC2 e RDS (controle de custos)
└── envs/                          # Parametrização por ambiente (INF-11, RES-04)
    ├── integracao/                # Integração (modo econômico: multi_az=false, enable_rds_rotation=false, scheduler ativo ligando app1)
    ├── hml/                       # Homologação (HA completo: multi_az=true, enable_rds_rotation=true, sem scheduler)
    └── prod/                      # Produção (HA completo + deletion_protection=true + skip_final_snapshot=false)
```

---

## 2. Mapeamento de Requisitos de Infraestrutura (INF-01 a INF-12)

| Requisito | Descrição | Recurso Terraform | Módulo |
|---|---|---|---|
| **INF-01** | VPC e Sub-redes Públicas/Privadas em ≥ 2 AZs | `aws_vpc`, `aws_subnet` (**7 subnets** em `us-east-2a`/`b`: 2 públicas, 2 app, 1 msg, 2 db) | `modules/network` |
| **INF-02** | Security Groups dedicados sem porta 22 | `aws_security_group` (`alb_sg`, `app_sg`, `msg_sg`, `rds_sg`, incluindo porta Raft `33145` e Redis `6379`) | `modules/security` |
| **INF-03** | ALB com health check `/health/ready`, HTTP→HTTPS e WAF | `aws_lb`, `aws_lb_target_group`, `aws_lb_listener`, `aws_wafv2_web_acl` | `modules/alb` |
| **INF-04** | 2 EC2 `t3.large` Ubuntu 22.04 gp3 50 GB em AZs distintas | `aws_instance` (2x), `aws_lb_target_group_attachment` | `modules/compute_app` |
| **INF-05** | 1 EC2 `t3.large` para Redpanda `rp-2` e Redis compartilhado (`6379`) | `aws_instance` (1x) em sub-rede privada com SG `msg_sg` | `modules/compute_msg` |
| **INF-06** | PostgreSQL 17 RDS Multi-AZ sem acesso público | `aws_db_instance` (`engine_version = "17"`, `postgres17`, `rds.force_ssl=1`, `gp3` 50–200 GB, backup 7d) | `modules/rds` |
| **INF-07** | Acesso administrativo exclusivo via AWS SSM | `aws_iam_role_policy_attachment` (SSM Core, sem SSH / sem `key_name`) | `modules/security` |
| **INF-08** | IAM com privilégio mínimo (sem `*:*`) | `aws_iam_policy` (escopo restrito para EC2 e usuário `ci-deployer` em `ci_cd.tf`) | `modules/security` |
| **INF-09** | Repositórios ECR com scan e tags imutáveis | 18 `aws_ecr_repository` (`IMMUTABLE`, `scan_on_push = true`, retenção 30 imagens) | `modules/ecr` |
| **INF-10** | Alerta de orçamento AWS Budgets a 80% de US\$ 500 | `aws_budgets_budget` (limite US\$ 500, 80% real + 100% forecast) | `modules/budgets` |
| **INF-11** | Parametrização por ambiente e tags padrão | Estrutura `envs/` com `backend.tf.example` e tags `Projeto`, `Ambiente`, `Responsavel` | `envs/*` |
| **INF-12** | Bootstrap automatizado via `user_data` | Scripts `user_data_app.sh` e `user_data_msg.sh` | `scripts/` |

---

## 3. Pré-Requisitos e Decisões Técnicas

1. **Terraform CLI:** versão $\ge$ 1.7.0 (`terraform version`).
2. **AWS CLI v2:** configurada com credenciais ativas (`aws sts get-caller-identity`).
3. **Permissões IAM:** usuário ou role com privilégios para criar rede, EC2, RDS, Secrets Manager, CloudWatch, ECR, WAF, EventBridge Scheduler e IAM.
4. **Região e Ajustes Validados em Deploy Real:**
   - **Região (`us-east-2` — Ohio):** adotada devido à restrição de SCP da conta AWS, mantendo a mesma tabela de preços de `us-east-1` e AZs derivadas dinamicamente (`us-east-2a`, `us-east-2b`).
   - **Descoberta de AMI via SSM:** `compute_app` e `compute_msg` obtêm a AMI oficial do Ubuntu 22.04 LTS via `data "aws_ssm_parameter"` (`/aws/service/canonical/ubuntu/server/22.04/stable/current/amd64/hvm/ebs-gp2/ami-id`), com variável opcional `ami_id` em `integracao`.
   - **WAF no módulo `alb` (`enable_waf`):** `aws_wafv2_web_acl` (regras gerenciadas Common e Known Bad Inputs) vive em `modules/alb/main.tf` (com bloco `moved {}` nos `envs/*` para compatibilidade de state).
   - **KMS para CloudWatch Logs:** `modules/observability` declara *key policy* explícita autorizando `logs.<região>.amazonaws.com` a criptografar os 2 Log Groups (`/aws/ec2/portal-b2b/<env>/apps` e `.../redpanda`, retenção de 30 dias).
   - **RDS PostgreSQL 17 (`BDSD`):** utiliza `engine_version = "17"`, `allow_major_version_upgrade = true` e parameter group `postgres17` para 100% de paridade com o repositório [`zzMaverick/BDSD`](https://github.com/zzMaverick/BDSD) e o ambiente local (`postgres:17.6-alpine`).
   - **Modo Econômico em `integracao` vs HA Completo (`hml`/`prod`):** para preservar créditos AWS durante o desenvolvimento, `envs/integracao/main.tf` mantém `multi_az = false`, `enable_rds_rotation = false` e `module "scheduler"` ativo (desliga EC2 + RDS às 00:00 BRT e religa RDS + `msg` às 09:50 BRT e apenas `app1` às 09:58 BRT). Para virar `integracao` para HA completo, siga [`checklist_producao.txt`](../checklist_producao.txt).

---

## 4. Guia de Execução Passo a Passo

### 4.1 Escolha do Ambiente
```bash
cd terraform/envs/integracao   # ou hml / prod
```

### 4.2 Configuração de Variáveis
```bash
cp terraform.tfvars.example terraform.tfvars
chmod 600 terraform.tfvars
```
*Atenção (Regra R3):* nunca versione `terraform.tfvars` nem `terraform.tfstate`.

### 4.3 Inicialização (`init`) e Backend Remoto S3
```bash
terraform init
```
*Para ativar o backend remoto S3 + DynamoDB Lock (`INF-11`, `RES-10`):*
```bash
# A partir da raiz do repositório:
./scripts/aws-bootstrap-tfstate.sh integracao us-east-2
cp terraform/envs/integracao/backend.tf.example terraform/envs/integracao/backend.tf
cd terraform/envs/integracao && terraform init -migrate-state
```

### 4.4 Formatação, Validação, Planejamento e Aplicação
```bash
terraform fmt -check -recursive ../../
terraform validate
terraform plan -out=tfplan
terraform apply tfplan
```

### 4.5 Destruição Controlada (`destroy`)
```bash
terraform destroy -auto-approve
```
*(Nota: no ambiente `prod`, o RDS possui `deletion_protection = true` e `skip_final_snapshot = false`. Ajuste essas flags em `envs/prod/main.tf` antes de destruir.)*

---

## 5. Acesso Administrativo via AWS SSM (Sem Porta 22)

Utilize o utilitário [`scripts/aws-ops.sh`](../scripts/aws-ops.sh) (ou `make aws-app1`, `make aws-app2`, `make aws-msg`) ou comandos diretos da AWS CLI:

```bash
# 1. Obter o ID da instância EC2 de aplicação app1
INSTANCE_ID=$(aws ec2 describe-instances \
  --filters "Name=tag:Name,Values=portal-b2b-integracao-app1" "Name=instance-state-name,Values=running" \
  --query "Reservations[0].Instances[0].InstanceId" --output text)

# 2. Iniciar sessão shell segura via AWS Systems Manager
aws ssm start-session --target "$INSTANCE_ID"

# 3. Encaminhamento de porta seguro para PgAdmin (5050), Kafka UI (8090) ou Uptime Kuma (3001)
aws ssm start-session --target "$INSTANCE_ID" \
  --document-name AWS-StartPortForwardingSession \
  --parameters '{"portNumber":["5050"],"localPortNumber":["5050"]}'
```
Abra o navegador em `http://localhost:5050` para interagir com o PostgreSQL.
