# ==============================================================================
# Módulo de Agendamento de Energia (Stop/Start) - AWS EventBridge Scheduler
# Para EC2 + RDS às 00:00 BRT e inicia em ordem às 09:50 / 09:58 BRT
# ==============================================================================

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  name_prefix    = "${var.project_name}-${var.environment}"
  schedule_state = var.enabled ? "ENABLED" : "DISABLED"

  all_ec2_ids = distinct(concat(
    var.stop_ec2_instance_ids,
    var.start_msg_ec2_instance_ids,
    var.start_app_ec2_instance_ids
  ))

  ec2_arns = [
    for id in local.all_ec2_ids :
    "arn:aws:ec2:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:instance/${id}"
  ]

  rds_arn = "arn:aws:rds:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:db:${var.rds_instance_id}"
}

# Grupo de agendamentos para organização no console da AWS
resource "aws_scheduler_schedule_group" "this" {
  name = "${local.name_prefix}-power-schedule"
  tags = var.tags
}

# Role IAM assumida pelo EventBridge Scheduler (menor privilégio)
resource "aws_iam_role" "scheduler" {
  name = "${local.name_prefix}-power-scheduler-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          Service = "scheduler.amazonaws.com"
        }
        Action = "sts:AssumeRole"
        Condition = {
          StringEquals = {
            "aws:SourceAccount" = data.aws_caller_identity.current.account_id
          }
        }
      }
    ]
  })

  tags = var.tags
}

resource "aws_iam_role_policy" "scheduler" {
  name = "${local.name_prefix}-power-scheduler-policy"
  role = aws_iam_role.scheduler.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ManageEC2Power"
        Effect   = "Allow"
        Action   = ["ec2:StartInstances", "ec2:StopInstances"]
        Resource = local.ec2_arns
      },
      {
        Sid      = "ManageRDSPower"
        Effect   = "Allow"
        Action   = ["rds:StartDBInstance", "rds:StopDBInstance"]
        Resource = local.rds_arn
      }
    ]
  })
}

# 1. Stop EC2 (00:00 BRT) — desliga todas as instâncias (app1, app2, msg)
resource "aws_scheduler_schedule" "stop_ec2" {
  name                         = "${local.name_prefix}-stop-ec2"
  group_name                   = aws_scheduler_schedule_group.this.name
  description                  = "Para todas as instancias EC2 do ambiente ${var.environment}"
  state                        = local.schedule_state
  schedule_expression          = var.stop_cron
  schedule_expression_timezone = var.timezone

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = "arn:aws:scheduler:::aws-sdk:ec2:stopInstances"
    role_arn = aws_iam_role.scheduler.arn
    input = jsonencode({
      InstanceIds = var.stop_ec2_instance_ids
    })

    retry_policy {
      maximum_event_age_in_seconds = 180
      maximum_retry_attempts       = 1
    }
  }
}

# 2. Stop RDS (00:00 BRT)
resource "aws_scheduler_schedule" "stop_rds" {
  name                         = "${local.name_prefix}-stop-rds"
  group_name                   = aws_scheduler_schedule_group.this.name
  description                  = "Para a instancia RDS do ambiente ${var.environment}"
  state                        = local.schedule_state
  schedule_expression          = var.stop_cron
  schedule_expression_timezone = var.timezone

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = "arn:aws:scheduler:::aws-sdk:rds:stopDBInstance"
    role_arn = aws_iam_role.scheduler.arn
    input = jsonencode({
      DbInstanceIdentifier = var.rds_instance_id
    })

    retry_policy {
      maximum_event_age_in_seconds = 180
      maximum_retry_attempts       = 1
    }
  }
}

# 3. Start RDS (09:50 BRT) — inicia primeiro pois leva ~5-8 min
resource "aws_scheduler_schedule" "start_rds" {
  name                         = "${local.name_prefix}-start-rds"
  group_name                   = aws_scheduler_schedule_group.this.name
  description                  = "Inicia a instancia RDS do ambiente ${var.environment}"
  state                        = local.schedule_state
  schedule_expression          = var.start_infra_cron
  schedule_expression_timezone = var.timezone

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = "arn:aws:scheduler:::aws-sdk:rds:startDBInstance"
    role_arn = aws_iam_role.scheduler.arn
    input = jsonencode({
      DbInstanceIdentifier = var.rds_instance_id
    })

    retry_policy {
      maximum_event_age_in_seconds = 180
      maximum_retry_attempts       = 1
    }
  }
}

# 4. Start EC2 de Mensageria (09:50 BRT) — Redpanda + Redis
resource "aws_scheduler_schedule" "start_msg_ec2" {
  name                         = "${local.name_prefix}-start-msg-ec2"
  group_name                   = aws_scheduler_schedule_group.this.name
  description                  = "Inicia a EC2 de mensageria (Redpanda/Redis) do ambiente ${var.environment}"
  state                        = local.schedule_state
  schedule_expression          = var.start_infra_cron
  schedule_expression_timezone = var.timezone

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = "arn:aws:scheduler:::aws-sdk:ec2:startInstances"
    role_arn = aws_iam_role.scheduler.arn
    input = jsonencode({
      InstanceIds = var.start_msg_ec2_instance_ids
    })

    retry_policy {
      maximum_event_age_in_seconds = 180
      maximum_retry_attempts       = 1
    }
  }
}

# 5. Start EC2 de Aplicação (09:58 BRT) — após RDS e mensageria subirem
resource "aws_scheduler_schedule" "start_app_ec2" {
  name                         = "${local.name_prefix}-start-app-ec2"
  group_name                   = aws_scheduler_schedule_group.this.name
  description                  = "Inicia as EC2 de aplicacao ativas do ambiente ${var.environment}"
  state                        = local.schedule_state
  schedule_expression          = var.start_app_cron
  schedule_expression_timezone = var.timezone

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = "arn:aws:scheduler:::aws-sdk:ec2:startInstances"
    role_arn = aws_iam_role.scheduler.arn
    input = jsonencode({
      InstanceIds = var.start_app_ec2_instance_ids
    })

    retry_policy {
      maximum_event_age_in_seconds = 180
      maximum_retry_attempts       = 1
    }
  }
}
