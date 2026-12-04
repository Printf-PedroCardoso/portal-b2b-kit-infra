# ==============================================================================
# Ambiente de Integração - Portal B2B Distribuído (INF-11, RES-04)
# ==============================================================================

terraform {
  required_version = ">= 1.7.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.5"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }
}

locals {
  environment = "integracao"
  standard_tags = {
    Projeto     = var.project_name
    Ambiente    = local.environment
    Responsavel = "Equipe Infraestrutura"
  }
}

provider "aws" {
  region = var.aws_region
  default_tags {
    tags = local.standard_tags
  }
}

# 1. Módulo de Rede
module "network" {
  source       = "../../modules/network"
  environment  = local.environment
  project_name = var.project_name
  tags         = local.standard_tags
}

# 2. Módulo de Segurança (Security Groups & IAM)
module "security" {
  source            = "../../modules/security"
  environment       = local.environment
  project_name      = var.project_name
  vpc_id            = module.network.vpc_id
  enable_dba_access = true
  dba_usernames     = var.dba_usernames
  tags              = local.standard_tags
}

# 3. Módulo de Segredos (RNF-19, RNF-25)
module "secrets" {
  source                      = "../../modules/secrets"
  environment                 = local.environment
  project_name                = var.project_name
  db_admin_password           = var.db_admin_password
  db_ddl_password             = var.db_ddl_password
  jwt_secret_key              = var.jwt_secret_key
  enable_rds_rotation         = false # Economia/continuidade em integracao; trocar para true na entrega/producao (RNF-25)
  rds_rotation_days           = 90
  rds_host                    = split(":", module.rds.endpoint)[0]
  rotation_subnet_ids         = module.network.private_app_subnet_ids
  rotation_security_group_ids = [module.security.app_security_group_id]
  tags                        = local.standard_tags
}

# 4. Módulo de Banco de Dados RDS Multi-AZ
module "rds" {
  source                  = "../../modules/rds"
  environment             = local.environment
  project_name            = var.project_name
  admin_username          = "portal_admin"
  admin_password          = var.db_admin_password
  subnet_ids              = module.network.private_db_subnet_ids
  security_group_id       = module.security.rds_security_group_id
  allocated_storage       = 50
  max_allocated_storage   = 200
  multi_az                = false # Economia de creditos em integracao; voltar para true na entrega/INF-06
  apply_immediately       = true
  backup_retention_period = 7
  deletion_protection     = false
  skip_final_snapshot     = true
  tags                    = local.standard_tags
}

# Migração de state sem recriação: WAF movido de observability para alb (zero downtime)
moved {
  from = module.observability.aws_wafv2_web_acl.this
  to   = module.alb.aws_wafv2_web_acl.this
}

# 5. Módulo do Application Load Balancer & WAF
module "alb" {
  source            = "../../modules/alb"
  environment       = local.environment
  project_name      = var.project_name
  vpc_id            = module.network.vpc_id
  public_subnet_ids = module.network.public_subnet_ids
  security_group_id = module.security.alb_security_group_id
  domain_name       = var.domain_name
  route53_zone_id   = var.route53_zone_id
  certificate_arn   = var.certificate_arn
  tags              = local.standard_tags
}

# 6. Módulo de Computação: Aplicações Ativo-Ativo (app1 e app2)
module "compute_app" {
  source                = "../../modules/compute_app"
  environment           = local.environment
  project_name          = var.project_name
  ami_id                = var.ami_id
  subnet_ids            = module.network.private_app_subnet_ids
  security_group_ids    = [module.security.app_security_group_id]
  iam_instance_profile  = module.security.ec2_instance_profile_name
  target_group_arn      = module.alb.target_group_arn
  user_data_script_path = "${path.module}/../../scripts/user_data_app.sh"
  tags                  = local.standard_tags
}

# 7. Módulo de Computação: Mensageria Redpanda rp-2
module "compute_msg" {
  source                = "../../modules/compute_msg"
  environment           = local.environment
  project_name          = var.project_name
  ami_id                = var.ami_id
  subnet_id             = module.network.private_msg_subnet_id
  security_group_ids    = [module.security.msg_security_group_id]
  iam_instance_profile  = module.security.ec2_instance_profile_name
  user_data_script_path = "${path.module}/../../scripts/user_data_msg.sh"
  tags                  = local.standard_tags
}

# 8. Módulo de Observabilidade (Logs, Alarmes, SNS e Dashboard)
module "observability" {
  source                  = "../../modules/observability"
  environment             = local.environment
  project_name            = var.project_name
  alert_email             = var.alert_email
  additional_alert_emails = var.additional_alert_emails
  alb_arn_suffix          = module.alb.alb_arn_suffix
  target_group_arn_suffix = module.alb.target_group_arn_suffix
  rds_instance_id         = module.rds.db_instance_id
  ec2_instance_ids = {
    app1 = module.compute_app.instance_ids[0]
    app2 = module.compute_app.instance_ids[1]
    msg  = module.compute_msg.instance_id
  }
  tags = local.standard_tags
}

# 9. Módulo de Repositórios ECR
module "ecr" {
  source       = "../../modules/ecr"
  environment  = local.environment
  project_name = var.project_name
  tags         = local.standard_tags
}

# 10. Módulo de Governança Orçamentária
module "budgets" {
  source            = "../../modules/budgets"
  environment       = local.environment
  project_name      = var.project_name
  monthly_limit_usd = "500"
  subscriber_emails = distinct(concat([var.alert_email], var.additional_alert_emails))
  tags              = local.standard_tags
}

# 11. Módulo de Agendamento de Energia (Stop 00:00 BRT / Start 09:50-09:58 BRT)
module "scheduler" {
  source                     = "../../modules/scheduler"
  environment                = local.environment
  project_name               = var.project_name
  rds_instance_id            = "${var.project_name}-${local.environment}-rds"
  stop_ec2_instance_ids      = concat(module.compute_app.instance_ids, [module.compute_msg.instance_id])
  start_msg_ec2_instance_ids = [module.compute_msg.instance_id]
  # Enquanto estiver em desenvolvimento, liga apenas app1 (app2 fica parada economizando créditos).
  # Para voltar ao ativo-ativo na entrega/testes de carga, troque para: module.compute_app.instance_ids
  start_app_ec2_instance_ids = [module.compute_app.instance_ids[0]]
  tags                       = local.standard_tags
}
