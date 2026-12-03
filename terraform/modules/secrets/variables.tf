variable "environment" {
  type        = string
  description = "Nome do ambiente"
}

variable "project_name" {
  type        = string
  description = "Nome do projeto"
  default     = "portal-b2b"
}

variable "db_admin_password" {
  type        = string
  description = "Senha do usuário administrador portal_admin"
  sensitive   = true
}

variable "db_ddl_password" {
  type        = string
  description = "Senha da role DDL portal_ddl"
  sensitive   = true
}

variable "jwt_secret_key" {
  type        = string
  description = "Chave secreta ou privada para emissão de JWT"
  sensitive   = true
}

variable "enable_rds_rotation" {
  type        = bool
  description = "Habilita rotação automática <= 90 dias das credenciais do RDS via AWS Secrets Manager (RNF-25)"
  default     = false
}

variable "rds_rotation_days" {
  type        = number
  description = "Intervalo em dias para rotação automática de credenciais do RDS (RNF-25: <= 90 dias)"
  default     = 90
}

variable "rds_host" {
  type        = string
  description = "Host/endpoint do RDS PostgreSQL (sem porta) para metadados de rotação"
  default     = ""
}

variable "rotation_subnet_ids" {
  type        = list(string)
  description = "Sub-redes privadas onde a Lambda de rotação do RDS executa"
  default     = []
}

variable "rotation_security_group_ids" {
  type        = list(string)
  description = "Security Groups associados à Lambda de rotação do RDS (ex: app_sg)"
  default     = []
}

variable "tags" {
  type        = map(string)
  description = "Tags padronizadas"
  default     = {}
}
