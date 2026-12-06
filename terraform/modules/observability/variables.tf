variable "environment" {
  type        = string
  description = "Nome do ambiente"
}

variable "project_name" {
  type        = string
  description = "Nome do projeto"
  default     = "portal-b2b"
}

variable "log_retention_days" {
  type        = number
  description = "Dias de retenção dos logs no CloudWatch (RNF-36: 30 dias)"
  default     = 30
}

variable "alert_email" {
  type        = string
  description = "E-mail principal de destino para notificações críticas via SNS"
  default     = "ops-alertas@portalb2b.local"
}

variable "additional_alert_emails" {
  type        = list(string)
  description = "Lista opcional de e-mails adicionais para receber alertas via SNS"
  default     = []
}

variable "enable_alb_alarm" {
  type        = bool
  description = "Habilita o alarme de instâncias não saudáveis no ALB (evita dependência de count em atributo conhecido só após apply)"
  default     = true
}

variable "alb_arn_suffix" {
  type        = string
  description = "ARN suffix do ALB para métricas CloudWatch"
  default     = ""
}

variable "target_group_arn_suffix" {
  type        = string
  description = "ARN suffix do Target Group para métricas CloudWatch"
  default     = ""
}

variable "enable_rds_alarm" {
  type        = bool
  description = "Habilita o alarme de conexões elevadas no RDS"
  default     = true
}

variable "rds_instance_id" {
  type        = string
  description = "Identificador da instância RDS PostgreSQL para alarmes e dashboard (RNF-34)"
  default     = ""
}

variable "ec2_instance_ids" {
  type        = map(string)
  description = "Mapa de rótulo (ex: app1, app2, msg) para Instance ID das EC2 monitoradas no dashboard (RNF-30)"
  default     = {}
}

variable "tags" {
  type        = map(string)
  description = "Tags padronizadas"
  default     = {}
}
