# ==============================================================================
# Módulo de Observabilidade e Monitoramento - RNF-22, RNF-33, RNF-35, RNF-36
# ==============================================================================

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# Chave KMS para criptografia em repouso dos logs (RNF-36)
resource "aws_kms_key" "logs" {
  description             = "Chave KMS para criptografia do CloudWatch Log Group"
  deletion_window_in_days = 7
  enable_key_rotation     = true

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "EnableIAMUserPermissions"
        Effect = "Allow"
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action   = "kms:*"
        Resource = "*"
      },
      {
        Sid    = "AllowCloudWatchLogs"
        Effect = "Allow"
        Principal = {
          Service = "logs.${data.aws_region.current.name}.amazonaws.com"
        }
        Action = [
          "kms:Encrypt*",
          "kms:Decrypt*",
          "kms:ReEncrypt*",
          "kms:GenerateDataKey*",
          "kms:Describe*"
        ]
        Resource = "*"
        Condition = {
          ArnLike = {
            "kms:EncryptionContext:aws:logs:arn" = [
              "arn:aws:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:log-group:/aws/ec2/${var.project_name}/${var.environment}/*",
              "arn:aws:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:log-group:/aws/rds/instance/${var.project_name}-${var.environment}-rds/*",
              "arn:aws:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:log-group:/aws/lambda/${var.project_name}-${var.environment}-*"
            ]
          }
        }
      }
    ]
  })

  tags = var.tags
}

# 1. CloudWatch Log Group com retenção de 30 dias e criptografia KMS (RNF-36)
resource "aws_cloudwatch_log_group" "apps" {
  name              = "/aws/ec2/${var.project_name}/${var.environment}/apps"
  retention_in_days = var.log_retention_days # 30 dias
  kms_key_id        = aws_kms_key.logs.arn

  tags = merge(
    var.tags,
    {
      Name = "${var.project_name}-${var.environment}-apps-logs"
    }
  )
}

resource "aws_cloudwatch_log_group" "redpanda" {
  name              = "/aws/ec2/${var.project_name}/${var.environment}/redpanda"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.logs.arn

  tags = merge(
    var.tags,
    {
      Name = "${var.project_name}-${var.environment}-redpanda-logs"
    }
  )
}

resource "aws_cloudwatch_log_group" "rds_postgresql" {
  count             = var.enable_rds_alarm ? 1 : 0
  name              = "/aws/rds/instance/${var.project_name}-${var.environment}-rds/postgresql"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.logs.arn

  tags = merge(
    var.tags,
    {
      Name = "${var.project_name}-${var.environment}-rds-postgresql-logs"
    }
  )
}

resource "aws_cloudwatch_log_group" "rds_rotator_lambda" {
  name              = "/aws/lambda/${var.project_name}-${var.environment}-rds-rotator"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.logs.arn

  tags = merge(
    var.tags,
    {
      Name = "${var.project_name}-${var.environment}-rds-rotator-logs"
    }
  )
}

# 2. Tópico SNS para Notificações de Alarme (RNF-35)
resource "aws_sns_topic" "alerts" {
  name = "${var.project_name}-${var.environment}-alerts-topic"
  tags = var.tags
}

resource "aws_sns_topic_subscription" "email" {
  count     = var.alert_email != "" ? 1 : 0
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

resource "aws_sns_topic_subscription" "additional_emails" {
  for_each  = toset([for e in var.additional_alert_emails : e if e != "" && e != var.alert_email])
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = each.value
}

# 3. Alarme de Falha em Instâncias de Aplicação (RNF-02, RNF-05, RNF-35)
resource "aws_cloudwatch_metric_alarm" "unhealthy_hosts" {
  count               = var.enable_alb_alarm ? 1 : 0
  alarm_name          = "${var.project_name}-${var.environment}-unhealthy-hosts-alarm"
  comparison_operator = "GreaterThanOrEqualToThreshold"
  evaluation_periods  = 1
  metric_name         = "UnHealthyHostCount"
  namespace           = "AWS/ApplicationELB"
  period              = 60 # Resolução padrão de métricas AWS/ApplicationELB (1 min)
  statistic           = "Maximum"
  threshold           = 1
  alarm_description   = "Dispara quando ao menos 1 instancia de aplicacao falha no health check profundo"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]

  dimensions = {
    TargetGroup  = var.target_group_arn_suffix
    LoadBalancer = var.alb_arn_suffix
  }

  tags = var.tags
}

# 4. Alarme de Consumer Lag do Redpanda > 1000 por 2 minutos (RNF-33)
resource "aws_cloudwatch_metric_alarm" "kafka_consumer_lag" {
  alarm_name          = "${var.project_name}-${var.environment}-kafka-consumer-lag-alarm"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "ConsumerLag"
  namespace           = "PortalB2B/${var.environment}"
  period              = 60
  statistic           = "Maximum"
  threshold           = 1000
  alarm_description   = "Alerta se o atraso de consumo de eventos exceder 1000 mensagens por 2 minutos"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]

  tags = var.tags
}

# 5. Alarme de Conexões Elevadas no RDS PostgreSQL (RNF-34, RNF-10)
resource "aws_cloudwatch_metric_alarm" "rds_high_connections" {
  count               = var.enable_rds_alarm ? 1 : 0
  alarm_name          = "${var.project_name}-${var.environment}-rds-high-connections-alarm"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "DatabaseConnections"
  namespace           = "AWS/RDS"
  period              = 60
  statistic           = "Average"
  threshold           = 80
  alarm_description   = "Dispara quando o numero de conexoes ativas no RDS PostgreSQL exceder 80 por 2 minutos (RNF-34)"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]

  dimensions = {
    DBInstanceIdentifier = var.rds_instance_id
  }

  tags = var.tags
}

# 6. CloudWatch Dashboard Consolidado de Observabilidade (RNF-30, RNF-33, RNF-34)
locals {
  cw_namespace = "PortalB2B/${var.environment}"

  ec2_cpu_metrics = [
    for label, id in var.ec2_instance_ids : ["AWS/EC2", "CPUUtilization", "InstanceId", id, { label = label }]
  ]

  ec2_mem_metrics = [
    for label, id in var.ec2_instance_ids : [local.cw_namespace, "mem_used_percent", "InstanceId", id, { label = label }]
  ]

  ec2_disk_metrics = [
    for label, id in var.ec2_instance_ids : [local.cw_namespace, "disk_used_percent", "InstanceId", id, "path", "/", { label = label }]
  ]

  ec2_net_metrics = concat(
    [for label, id in var.ec2_instance_ids : ["AWS/EC2", "NetworkIn", "InstanceId", id, { label = "${label} In" }]],
    [for label, id in var.ec2_instance_ids : ["AWS/EC2", "NetworkOut", "InstanceId", id, { label = "${label} Out" }]]
  )

  dashboard_widgets = concat(
    # Linha 0: EC2 (CPU, Memória, Disco, Rede) - RNF-30
    length(var.ec2_instance_ids) > 0 ? tolist([
      {
        type   = "metric"
        x      = 0
        y      = 0
        width  = 6
        height = 6
        properties = {
          title   = "EC2 - CPU (%)"
          region  = data.aws_region.current.name
          stat    = "Average"
          period  = 60
          view    = "timeSeries"
          metrics = local.ec2_cpu_metrics
          yAxis   = { left = { min = 0, max = 100 } }
        }
      }
    ]) : [],
    length(var.ec2_instance_ids) > 0 ? tolist([
      {
        type   = "metric"
        x      = 6
        y      = 0
        width  = 6
        height = 6
        properties = {
          title   = "EC2 - Memoria (%)"
          region  = data.aws_region.current.name
          stat    = "Average"
          period  = 60
          view    = "timeSeries"
          metrics = local.ec2_mem_metrics
          yAxis   = { left = { min = 0, max = 100 } }
        }
      }
    ]) : [],
    length(var.ec2_instance_ids) > 0 ? tolist([
      {
        type   = "metric"
        x      = 12
        y      = 0
        width  = 6
        height = 6
        properties = {
          title   = "EC2 - Disco / (%)"
          region  = data.aws_region.current.name
          stat    = "Average"
          period  = 60
          view    = "timeSeries"
          metrics = local.ec2_disk_metrics
          yAxis   = { left = { min = 0, max = 100 } }
        }
      }
    ]) : [],
    length(var.ec2_instance_ids) > 0 ? tolist([
      {
        type   = "metric"
        x      = 18
        y      = 0
        width  = 6
        height = 6
        properties = {
          title   = "EC2 - Rede (Bytes)"
          region  = data.aws_region.current.name
          stat    = "Sum"
          period  = 60
          view    = "timeSeries"
          metrics = local.ec2_net_metrics
        }
      }
    ]) : [],
    # Linha 1: ALB (Saúde, 5XX, Latência p95) - RNF-02 / RNF-35
    var.alb_arn_suffix != "" && var.target_group_arn_suffix != "" ? tolist([
      {
        type   = "metric"
        x      = 0
        y      = 6
        width  = 8
        height = 6
        properties = {
          title  = "ALB - Unhealthy Hosts"
          region = data.aws_region.current.name
          stat   = "Maximum"
          period = 60
          view   = "timeSeries"
          metrics = [
            ["AWS/ApplicationELB", "UnHealthyHostCount", "TargetGroup", var.target_group_arn_suffix, "LoadBalancer", var.alb_arn_suffix]
          ]
          yAxis = { left = { min = 0 } }
        }
      }
    ]) : [],
    var.alb_arn_suffix != "" && var.target_group_arn_suffix != "" ? tolist([
      {
        type   = "metric"
        x      = 8
        y      = 6
        width  = 8
        height = 6
        properties = {
          title  = "ALB - Erros 5XX (ELB & Target)"
          region = data.aws_region.current.name
          stat   = "Sum"
          period = 60
          view   = "timeSeries"
          metrics = [
            ["AWS/ApplicationELB", "HTTPCode_ELB_5XX_Count", "LoadBalancer", var.alb_arn_suffix, { label = "ELB 5XX" }],
            ["AWS/ApplicationELB", "HTTPCode_Target_5XX_Count", "LoadBalancer", var.alb_arn_suffix, { label = "Target 5XX" }]
          ]
          yAxis = { left = { min = 0 } }
        }
      }
    ]) : [],
    var.alb_arn_suffix != "" && var.target_group_arn_suffix != "" ? tolist([
      {
        type   = "metric"
        x      = 16
        y      = 6
        width  = 8
        height = 6
        properties = {
          title  = "ALB - TargetResponseTime (p95)"
          region = data.aws_region.current.name
          stat   = "p95"
          period = 60
          view   = "timeSeries"
          metrics = [
            ["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", var.alb_arn_suffix, { label = "Latencia p95 (s)" }]
          ]
        }
      }
    ]) : [],
    # Linha 2: RDS PostgreSQL (Conexões, CPU, Memória Livre, Latência I/O) - RNF-34
    var.rds_instance_id != "" ? tolist([
      {
        type   = "metric"
        x      = 0
        y      = 12
        width  = 6
        height = 6
        properties = {
          title  = "RDS - DatabaseConnections"
          region = data.aws_region.current.name
          stat   = "Average"
          period = 60
          view   = "timeSeries"
          metrics = [
            ["AWS/RDS", "DatabaseConnections", "DBInstanceIdentifier", var.rds_instance_id]
          ]
          annotations = {
            horizontal = [
              { label = "Limite Alarme (80)", value = 80 }
            ]
          }
        }
      }
    ]) : [],
    var.rds_instance_id != "" ? tolist([
      {
        type   = "metric"
        x      = 6
        y      = 12
        width  = 6
        height = 6
        properties = {
          title  = "RDS - CPU (%)"
          region = data.aws_region.current.name
          stat   = "Average"
          period = 60
          view   = "timeSeries"
          metrics = [
            ["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", var.rds_instance_id]
          ]
          yAxis = { left = { min = 0, max = 100 } }
        }
      }
    ]) : [],
    var.rds_instance_id != "" ? tolist([
      {
        type   = "metric"
        x      = 12
        y      = 12
        width  = 6
        height = 6
        properties = {
          title  = "RDS - FreeableMemory (Bytes)"
          region = data.aws_region.current.name
          stat   = "Average"
          period = 60
          view   = "timeSeries"
          metrics = [
            ["AWS/RDS", "FreeableMemory", "DBInstanceIdentifier", var.rds_instance_id]
          ]
        }
      }
    ]) : [],
    var.rds_instance_id != "" ? tolist([
      {
        type   = "metric"
        x      = 18
        y      = 12
        width  = 6
        height = 6
        properties = {
          title  = "RDS - Latencia Leitura/Escrita (s)"
          region = data.aws_region.current.name
          stat   = "Average"
          period = 60
          view   = "timeSeries"
          metrics = [
            ["AWS/RDS", "ReadLatency", "DBInstanceIdentifier", var.rds_instance_id, { label = "ReadLatency" }],
            ["AWS/RDS", "WriteLatency", "DBInstanceIdentifier", var.rds_instance_id, { label = "WriteLatency" }]
          ]
        }
      }
    ]) : [],
    # Linha 3: Redpanda Consumer Lag - RNF-33
    [
      {
        type   = "metric"
        x      = 0
        y      = 18
        width  = 24
        height = 6
        properties = {
          title  = "Redpanda - ConsumerLag (Mensagens)"
          region = data.aws_region.current.name
          stat   = "Maximum"
          period = 60
          view   = "timeSeries"
          metrics = [
            [local.cw_namespace, "ConsumerLag", { label = "ConsumerLag (Agregado Maximo)" }]
          ]
          annotations = {
            horizontal = [
              { label = "Limite Alarme RNF-33 (1000)", value = 1000 }
            ]
          }
          yAxis = { left = { min = 0 } }
        }
      }
    ]
  )
}

resource "aws_cloudwatch_dashboard" "main" {
  dashboard_name = "${var.project_name}-${var.environment}-observability"
  dashboard_body = jsonencode({
    widgets = local.dashboard_widgets
  })
}
