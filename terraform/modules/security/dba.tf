# ==============================================================================
# IAM de Acesso Dedicado para Equipe de Banco de Dados (DBA) - Requisito INF-08
#
# Concede acesso integral e seguro ao Amazon RDS do ambiente via AWS CLI + SSM:
#   1. Operacao completa do RDS (snapshots, restore/PITR, reboot, logs, metricas)
#   2. Leitura exclusiva do segredo de banco de dados no AWS Secrets Manager
#   3. Tunel SSM Port Forwarding exclusivo para o RDS (sem shell livre na EC2)
#   4. Protecao explicita contra exclusao acidental da instancia RDS principal
#
# Nota sobre SCP da conta (p-nsisc3mu):
#   A Service Control Policy da organizacao bloqueia iam:CreateGroup e
#   iam:CreateLoginProfile. Por isso a politica e anexada diretamente ao usuario
#   IAM (aws_iam_user_policy_attachment, mesmo padrao de ci_cd.tf) com acesso
#   programatico via Access Key. Acesso ao Console Web deve ser concedido via
#   IAM Identity Center (SSO) / administracao da organizacao, se disponivel.
# ==============================================================================

resource "aws_iam_policy" "dba" {
  count       = var.enable_dba_access ? 1 : 0
  name        = "${var.project_name}-${var.environment}-dba-policy"
  path        = "/dba/"
  description = "Acesso gerencial ao RDS, leitura de credenciais de banco e tunel SSM Port Forwarding (INF-02, INF-06, INF-07, INF-08)"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      # 1. Leitura geral do Amazon RDS (instancias, snapshots, eventos, logs)
      {
        Sid    = "RDSConsoleReadOnly"
        Effect = "Allow"
        Action = [
          "rds:Describe*",
          "rds:ListTagsForResource",
          "rds:DownloadDBLogFilePortion",
          "rds:DownloadCompleteDBLogFile"
        ]
        Resource = "*"
      },
      # 2. Operacao e administracao do RDS nos recursos do ambiente (start/stop/reboot/failover/modify/parameter groups)
      {
        Sid    = "RDSManageEnvironmentResources"
        Effect = "Allow"
        Action = [
          "rds:StartDBInstance",
          "rds:StopDBInstance",
          "rds:RebootDBInstance",
          "rds:ModifyDBInstance",
          "rds:CreateDBInstance",
          "rds:DeleteDBInstance",
          "rds:RestoreDBInstanceFromDBSnapshot",
          "rds:RestoreDBInstanceToPointInTime",
          "rds:CreateDBParameterGroup",
          "rds:ModifyDBParameterGroup",
          "rds:ResetDBParameterGroup",
          "rds:DeleteDBParameterGroup",
          "rds:AddTagsToResource",
          "rds:RemoveTagsFromResource"
        ]
        Resource = [
          "arn:aws:rds:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:db:${var.project_name}-${var.environment}-*",
          "arn:aws:rds:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:pg:*",
          "arn:aws:rds:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:subgrp:${var.project_name}-${var.environment}-*",
          "arn:aws:rds:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:og:*",
          "arn:aws:rds:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:snapshot:*"
        ]
      },
      # 3. Gestao de snapshots manuais e copias de backup (RNF-38, RNF-39, CA-06)
      {
        Sid    = "RDSManageSnapshots"
        Effect = "Allow"
        Action = [
          "rds:CreateDBSnapshot",
          "rds:CopyDBSnapshot",
          "rds:DeleteDBSnapshot",
          "rds:ModifyDBSnapshotAttribute"
        ]
        Resource = [
          "arn:aws:rds:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:db:${var.project_name}-${var.environment}-*",
          "arn:aws:rds:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:snapshot:*"
        ]
      },
      # 4. Protecao explicita contra exclusao acidental da instancia RDS principal
      {
        Sid    = "RDSProtectPrimaryInstanceDeletion"
        Effect = "Deny"
        Action = [
          "rds:DeleteDBInstance"
        ]
        Resource = [
          "arn:aws:rds:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:db:${var.project_name}-${var.environment}-rds"
        ]
      },
      # 5. Leitura de rede/KMS/Performance Insights necessaria para operacao do RDS e restore criptografado
      {
        Sid    = "RDSConsoleSupportReadOnly"
        Effect = "Allow"
        Action = [
          "ec2:DescribeVpcs",
          "ec2:DescribeSubnets",
          "ec2:DescribeSecurityGroups",
          "ec2:DescribeAvailabilityZones",
          "ec2:DescribeAccountAttributes",
          "ec2:DescribeInstances",
          "kms:ListAliases",
          "kms:DescribeKey",
          "pi:GetResourceMetrics",
          "pi:DescribeDimensionKeys",
          "pi:GetDimensionKeyDetails"
        ]
        Resource = "*"
      },
      {
        Sid    = "KMSGrantViaRDSForRestore"
        Effect = "Allow"
        Action = [
          "kms:CreateGrant"
        ]
        Resource = "*"
        Condition = {
          StringEquals = {
            "kms:ViaService" = "rds.${data.aws_region.current.name}.amazonaws.com"
          }
        }
      },
      # 6. Monitoramento: CloudWatch Metricas e Logs do PostgreSQL RDS (RNF-34)
      {
        Sid    = "CloudWatchRDSMetricsReadOnly"
        Effect = "Allow"
        Action = [
          "cloudwatch:DescribeAlarms",
          "cloudwatch:DescribeAlarmsForMetric",
          "cloudwatch:GetMetricData",
          "cloudwatch:GetMetricStatistics",
          "cloudwatch:ListMetrics",
          "cloudwatch:GetDashboard",
          "cloudwatch:ListDashboards"
        ]
        Resource = "*"
      },
      {
        Sid    = "CloudWatchRDSLogGroupsList"
        Effect = "Allow"
        Action = [
          "logs:DescribeLogGroups"
        ]
        Resource = "*"
      },
      {
        Sid    = "CloudWatchRDSLogsRead"
        Effect = "Allow"
        Action = [
          "logs:DescribeLogStreams",
          "logs:GetLogEvents",
          "logs:FilterLogEvents",
          "logs:StartQuery",
          "logs:StopQuery",
          "logs:GetQueryResults"
        ]
        Resource = [
          "arn:aws:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:log-group:/aws/rds/instance/${var.project_name}-${var.environment}-rds/*",
          "arn:aws:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:log-group:/aws/rds/instance/${var.project_name}-${var.environment}-rds/*:log-stream:*"
        ]
      },
      # 7. AWS Secrets Manager: leitura exclusiva das credenciais do banco do ambiente
      {
        Sid    = "SecretsManagerListForConsole"
        Effect = "Allow"
        Action = [
          "secretsmanager:ListSecrets"
        ]
        Resource = "*"
      },
      {
        Sid    = "SecretsManagerReadDatabaseSecret"
        Effect = "Allow"
        Action = [
          "secretsmanager:GetSecretValue",
          "secretsmanager:DescribeSecret",
          "secretsmanager:ListSecretVersionIds"
        ]
        Resource = [
          "arn:aws:secretsmanager:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:secret:${var.project_name}/${var.environment}/database*"
        ]
      },
      # 8. Tunel SSM Port Forwarding exclusivo para conectar ao RDS privado (sem shell livre na EC2)
      {
        Sid    = "SSMStartPortForwardingDocument"
        Effect = "Allow"
        Action = [
          "ssm:StartSession"
        ]
        Resource = [
          "arn:aws:ssm:${data.aws_region.current.name}::document/AWS-StartPortForwardingSessionToRemoteHost"
        ]
      },
      {
        Sid    = "SSMStartSessionAppInstances"
        Effect = "Allow"
        Action = [
          "ssm:StartSession"
        ]
        Resource = [
          "arn:aws:ec2:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:instance/*"
        ]
        Condition = {
          StringEquals = {
            "aws:ResourceTag/Ambiente" = var.environment
            "aws:ResourceTag/Role"     = "Application"
          }
        }
      },
      {
        Sid    = "SSMManageOwnSession"
        Effect = "Allow"
        Action = [
          "ssm:TerminateSession",
          "ssm:ResumeSession"
        ]
        Resource = [
          "arn:aws:ssm:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:session/$${aws:username}-*"
        ]
      },
      {
        Sid    = "SSMDescribeForTunnel"
        Effect = "Allow"
        Action = [
          "ssm:DescribeInstanceInformation"
        ]
        Resource = "*"
      }
    ]
  })

  tags = var.tags
}

resource "aws_iam_user" "dba" {
  for_each = var.enable_dba_access ? toset(var.dba_usernames) : toset([])
  name     = "${var.project_name}-${var.environment}-${each.value}"
  path     = "/dba/"
  tags     = merge(var.tags, { Role = "DBA" })
}

resource "aws_iam_user_policy_attachment" "dba" {
  for_each   = var.enable_dba_access ? toset(var.dba_usernames) : toset([])
  user       = aws_iam_user.dba[each.value].name
  policy_arn = aws_iam_policy.dba[0].arn
}

resource "aws_iam_access_key" "dba" {
  for_each = var.enable_dba_access ? toset(var.dba_usernames) : toset([])
  user     = aws_iam_user.dba[each.value].name
}
