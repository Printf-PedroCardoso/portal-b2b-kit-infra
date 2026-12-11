variable "aws_region" {
  type        = string
  description = "Região da AWS permitida pela SCP da conta (us-east-2)"
  default     = "us-east-2"
}

variable "project_name" {
  type        = string
  description = "Nome do projeto"
  default     = "portal-b2b"
}

variable "domain_name" {
  type        = string
  description = "Nome de domínio para o ambiente"
  default     = "hml.b2b.local"
}

variable "db_admin_password" {
  type        = string
  description = "Senha administrativa master do RDS PostgreSQL"
  sensitive   = true
}

variable "db_ddl_password" {
  type        = string
  description = "Senha do usuário de migração portal_ddl"
  sensitive   = true
}

variable "jwt_secret_key" {
  type        = string
  description = "Chave secreta para assinatura JWT"
  sensitive   = true
}

variable "alert_email" {
  type        = string
  description = "E-mail de alerta para monitoramento e orçamento"
  default     = "hml-alertas@portalb2b.local"
}

variable "additional_alert_emails" {
  type        = list(string)
  description = "E-mails adicionais para receber alertas via SNS e Budgets"
  default     = []
}

variable "route53_zone_id" {
  type        = string
  description = "ID da Hosted Zone no Amazon Route 53 (opcional — INF-03)"
  default     = ""
}

variable "certificate_arn" {
  type        = string
  description = "ARN do certificado ACM validado (opcional; se vazio gera autoassinado no ACM — INF-03)"
  default     = ""
}

variable "create_ecr" {
  type        = bool
  description = "Se false, reutiliza os repositorios ECR compartilhados (portal-b2b/*) ja existentes na conta AWS"
  default     = false
}

variable "app_instance_type" {
  type        = string
  description = "Tipo das instancias EC2 de aplicacao em HML (padrao t3.large; ajustavel se a conta tiver cota de vCPU limitada)"
  default     = "t3.large"
}

variable "ami_id" {
  type        = string
  description = "AMI fixa opcional do Ubuntu 22.04 LTS (vazio = busca dinamica via SSM Parameter Store)"
  default     = ""
}

variable "enforce_host_header" {
  type        = bool
  description = "Se true, bloqueia acesso direto pelo DNS cru do ALB (403) e exige Host igual a domain_name"
  default     = false
}
