# ==============================================================================
# Módulo de Gestão de Segredos - AWS Secrets Manager - RNF-19, RES-13, RNF-25
# ==============================================================================

data "aws_region" "current" {}

resource "random_password" "svc_passwords" {
  for_each = toset([
    "usuarios", "produtos", "fornecimentos", "demanda",
    "mercado", "negociacao", "pedidos", "logistica", "transportadoras"
  ])
  length  = 24
  special = false
}

# 1. Segredo de Banco de Dados: Master e Roles DDL/DML por Serviço (RFI-09.1 a RFI-09.3)
resource "aws_secretsmanager_secret" "database" {
  name                    = "${var.project_name}/${var.environment}/database"
  description             = "Credenciais segregadas de acesso ao PostgreSQL RDS"
  recovery_window_in_days = 0

  tags = var.tags
}

resource "aws_secretsmanager_secret_version" "database" {
  secret_id = aws_secretsmanager_secret.database.id
  secret_string = jsonencode({
    engine         = "postgres"
    host           = var.rds_host
    port           = 5432
    dbname         = "portal_b2b"
    username       = "portal_admin"
    password       = var.db_admin_password
    admin_user     = "portal_admin"
    admin_password = var.db_admin_password
    ddl_user       = "portal_ddl"
    ddl_password   = var.db_ddl_password
    roles = {
      svc_usuarios        = random_password.svc_passwords["usuarios"].result
      svc_produtos        = random_password.svc_passwords["produtos"].result
      svc_fornecimentos   = random_password.svc_passwords["fornecimentos"].result
      svc_demanda         = random_password.svc_passwords["demanda"].result
      svc_mercado         = random_password.svc_passwords["mercado"].result
      svc_negociacao      = random_password.svc_passwords["negociacao"].result
      svc_pedidos         = random_password.svc_passwords["pedidos"].result
      svc_logistica       = random_password.svc_passwords["logistica"].result
      svc_transportadoras = random_password.svc_passwords["transportadoras"].result
    }
  })

  lifecycle {
    ignore_changes = [secret_string]
  }
}

# 1.1 Rotação Automática de Credenciais do RDS <= 90 dias (RNF-25)
# Utiliza a aplicação oficial AWS SAR SecretsManagerRDSPostgreSQLRotationSingleUser
# executando dentro das sub-redes privadas da VPC (app_sg -> rds_sg:5432).
resource "aws_serverlessapplicationrepository_cloudformation_stack" "rds_rotation" {
  count          = var.enable_rds_rotation ? 1 : 0
  name           = "${var.project_name}-${var.environment}-rds-rotation"
  application_id = "arn:aws:serverlessrepo:us-east-1:297356227824:applications/SecretsManagerRDSPostgreSQLRotationSingleUser"
  capabilities   = ["CAPABILITY_IAM", "CAPABILITY_RESOURCE_POLICY"]

  parameters = {
    endpoint            = "https://secretsmanager.${data.aws_region.current.name}.amazonaws.com"
    functionName        = "${var.project_name}-${var.environment}-rds-rotator"
    vpcSubnetIds        = join(",", var.rotation_subnet_ids)
    vpcSecurityGroupIds = join(",", var.rotation_security_group_ids)
  }

  tags = var.tags
}

resource "aws_secretsmanager_secret_rotation" "database" {
  count               = var.enable_rds_rotation ? 1 : 0
  secret_id           = aws_secretsmanager_secret.database.id
  rotation_lambda_arn = aws_serverlessapplicationrepository_cloudformation_stack.rds_rotation[0].outputs["RotationLambdaARN"]
  rotate_immediately  = false # Ativa politica de rotacao <= 90 dias (RNF-25) sem quebrar conexoes/Multi-AZ durante o apply
  depends_on          = [aws_secretsmanager_secret_version.database]

  rotation_rules {
    automatically_after_days = var.rds_rotation_days # RNF-25: <= 90 dias
  }
}

# 2. Segredo de Autenticação JWT (RNF-17, D-12 — RS256/JWKS + fallback HS256)
resource "tls_private_key" "jwt_rsa" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

locals {
  effective_jwt_key_id = var.jwt_key_id != "" ? var.jwt_key_id : "${var.project_name}-${var.environment}-rsa-1"
}

resource "aws_secretsmanager_secret" "jwt" {
  name                    = "${var.project_name}/${var.environment}/auth-jwt"
  description             = "Chaves e segredos criptograficos para assinatura JWT"
  recovery_window_in_days = 0

  tags = var.tags
}

resource "aws_secretsmanager_secret_version" "jwt" {
  secret_id = aws_secretsmanager_secret.jwt.id
  secret_string = jsonencode({
    jwt_secret_key               = var.jwt_secret_key
    algorithm                    = var.jwt_algorithm
    key_id                       = local.effective_jwt_key_id
    rsa_private_key_pem          = trimspace(tls_private_key.jwt_rsa.private_key_pem_pkcs8)
    issuer                       = var.jwt_issuer
    audience                     = var.jwt_audience
    identity_base_url            = var.identity_base_url
    jwks_url                     = var.jwks_url
    access_token_expire_minutes  = 15
    refresh_token_expire_minutes = 480
  })
}

# 3. Segredo do Redpanda SASL/SCRAM (RNF-20) — superuser + usuários dedicados por serviço
resource "random_password" "redpanda_scram" {
  length  = 32
  special = false
}

resource "random_password" "kafka_svc_passwords" {
  for_each = toset([
    "usuarios", "produtos", "fornecimentos", "demanda",
    "mercado", "negociacao", "pedidos", "logistica", "transportadoras"
  ])
  length  = 24
  special = false
}

resource "aws_secretsmanager_secret" "redpanda" {
  name                    = "${var.project_name}/${var.environment}/redpanda"
  description             = "Credenciais SASL SCRAM para o cluster Redpanda (superuser e usuários por serviço)"
  recovery_window_in_days = 0

  tags = var.tags
}

resource "aws_secretsmanager_secret_version" "redpanda" {
  secret_id = aws_secretsmanager_secret.redpanda.id
  secret_string = jsonencode({
    super_user     = "admin"
    super_password = random_password.redpanda_scram.result
    mechanism      = "SCRAM-SHA-256"
    users = {
      svc_usuarios        = random_password.kafka_svc_passwords["usuarios"].result
      svc_produtos        = random_password.kafka_svc_passwords["produtos"].result
      svc_fornecimentos   = random_password.kafka_svc_passwords["fornecimentos"].result
      svc_demanda         = random_password.kafka_svc_passwords["demanda"].result
      svc_mercado         = random_password.kafka_svc_passwords["mercado"].result
      svc_negociacao      = random_password.kafka_svc_passwords["negociacao"].result
      svc_pedidos         = random_password.kafka_svc_passwords["pedidos"].result
      svc_logistica       = random_password.kafka_svc_passwords["logistica"].result
      svc_transportadoras = random_password.kafka_svc_passwords["transportadoras"].result
    }
  })
}

# 4. Segredo do Redis compartilhado (denylist de tokens do Identity-Service - RNF-19, RES-13)
resource "random_password" "redis_password" {
  length  = 32
  special = false
}

resource "aws_secretsmanager_secret" "redis" {
  name                    = "${var.project_name}/${var.environment}/redis"
  description             = "Credenciais de acesso ao Redis compartilhado (denylist Identity-Service)"
  recovery_window_in_days = 0

  tags = var.tags
}

resource "aws_secretsmanager_secret_version" "redis" {
  secret_id = aws_secretsmanager_secret.redis.id
  secret_string = jsonencode({
    password = random_password.redis_password.result
    port     = 6379
  })
}

# 5. Segredo permanente do usuarios-service: recuperacao de senha (Resend) e feature flags (issue #15)
# A chave resend_api_key eh populada fora do Terraform (via AWS CLI/Console) e preservada via ignore_changes.
resource "aws_secretsmanager_secret" "usuarios_email" {
  name                    = "${var.project_name}/${var.environment}/usuarios-email"
  description             = "Configuracoes de e-mail (Resend) e switches de eventos do usuarios-service (issue #15)"
  recovery_window_in_days = 0

  tags = var.tags
}

resource "aws_secretsmanager_secret_version" "usuarios_email" {
  secret_id = aws_secretsmanager_secret.usuarios_email.id
  secret_string = jsonencode({
    password_reset_enabled    = "false"
    password_reset_email_from = "Portal B2B <nao-responda@matheus-alves.dev>"
    resend_api_key            = ""
    empresa_event_enabled     = "false"
  })

  lifecycle {
    ignore_changes = [secret_string]
  }
}
