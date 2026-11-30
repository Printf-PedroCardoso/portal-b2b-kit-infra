output "apps_log_group_name" {
  description = "Nome do Log Group de aplicações"
  value       = aws_cloudwatch_log_group.apps.name
}

output "apps_log_group_arn" {
  description = "ARN do Log Group de aplicações"
  value       = aws_cloudwatch_log_group.apps.arn
}

output "sns_topic_arn" {
  description = "ARN do tópico SNS de alarmes"
  value       = aws_sns_topic.alerts.arn
}

output "dashboard_name" {
  description = "Nome do CloudWatch Dashboard consolidado de observabilidade"
  value       = aws_cloudwatch_dashboard.main.dashboard_name
}
