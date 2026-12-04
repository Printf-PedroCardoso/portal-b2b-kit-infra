variable "environment" {
  type        = string
  description = "Nome do ambiente"
}

variable "project_name" {
  type        = string
  description = "Nome do projeto"
  default     = "portal-b2b"
}

variable "vpc_id" {
  type        = string
  description = "ID da VPC"
}

variable "tags" {
  type        = map(string)
  description = "Tags padronizadas"
  default     = {}
}

variable "enable_dba_access" {
  type        = bool
  description = "Habilita grupo e usuarios IAM dedicados para a equipe de Banco de Dados (Console AWS RDS + Tunel SSM + Secrets Manager database)"
  default     = false
}

variable "dba_usernames" {
  type        = list(string)
  description = "Sufixos dos usuarios IAM da equipe de BD (ex: [\"dba\"] ou [\"dba-joao\", \"dba-maria\"]). Cada usuario recebe acesso ao Console AWS e Access Key para tunel SSM."
  default     = ["dba"]
}
