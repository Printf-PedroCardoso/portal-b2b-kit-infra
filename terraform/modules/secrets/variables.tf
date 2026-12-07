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
  description = "Chave secreta (HS256) ou chave privada PEM (RS256 — D-12/PA-05) para emissão de JWT"
  sensitive   = true
}

variable "jwt_algorithm" {
  type        = string
  description = "Algoritmo JWT no segredo (padrão HS256 em transição; alterar para RS256 quando Equipe A concluir migração D-12)"
  default     = "HS256"
}

variable "jwt_key_id" {
  type        = string
  description = "Identificador da chave RSA (kid) do Identity-Service, compartilhado entre app1 e app2 (issue #10)"
  default     = ""
}

variable "jwt_issuer" {
  type        = string
  description = "Issuer esperado na validação de tokens JWT RS256 emitidos pelo Identity-Service (D-12)"
  default     = "identity-service"
}

variable "jwt_audience" {
  type        = string
  description = "Audience esperada na validação de tokens JWT RS256 emitidos pelo Identity-Service (D-12)"
  default     = "b2b-platform"
}

variable "identity_base_url" {
  type        = string
  description = "URL base interna do Identity-Service usada pelos SDKs de validação RS256/JWKS"
  default     = "http://usuarios-service:8101"
}

variable "jwks_url" {
  type        = string
  description = "Endpoint JWKS do Identity-Service para validação offline RS256"
  default     = "http://usuarios-service:8101/.well-known/jwks.json"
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
