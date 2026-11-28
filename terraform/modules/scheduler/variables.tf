variable "environment" {
  type        = string
  description = "Nome do ambiente (ex.: integracao)"
}

variable "project_name" {
  type        = string
  description = "Nome do projeto"
  default     = "portal-b2b"
}

variable "enabled" {
  type        = bool
  description = "Habilita ou pausa todos os agendamentos de stop/start"
  default     = true
}

variable "timezone" {
  type        = string
  description = "Fuso horário IANA dos agendamentos"
  default     = "America/Sao_Paulo"
}

variable "stop_cron" {
  type        = string
  description = "Expressão cron EventBridge para desligar EC2 e RDS (padrão: 00:00 BRT)"
  default     = "cron(0 0 * * ? *)"
}

variable "start_infra_cron" {
  type        = string
  description = "Expressão cron EventBridge para ligar RDS e EC2 de mensageria (padrão: 09:50 BRT)"
  default     = "cron(50 9 * * ? *)"
}

variable "start_app_cron" {
  type        = string
  description = "Expressão cron EventBridge para ligar EC2 de aplicação após RDS/msg (padrão: 09:58 BRT)"
  default     = "cron(58 9 * * ? *)"
}

variable "rds_instance_id" {
  type        = string
  description = "Identificador da instância RDS a ser controlada"
}

variable "stop_ec2_instance_ids" {
  type        = list(string)
  description = "Lista de IDs das instâncias EC2 que serão desligadas no horário de stop"
}

variable "start_msg_ec2_instance_ids" {
  type        = list(string)
  description = "Lista de IDs das instâncias EC2 de mensageria que sobem junto com o RDS"
}

variable "start_app_ec2_instance_ids" {
  type        = list(string)
  description = "Lista de IDs das instâncias EC2 de aplicação que sobem após o RDS"
}

variable "tags" {
  type        = map(string)
  description = "Tags padronizadas"
  default     = {}
}
