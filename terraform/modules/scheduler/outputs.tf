output "schedule_group_name" {
  description = "Nome do grupo de agendamentos no AWS EventBridge Scheduler"
  value       = aws_scheduler_schedule_group.this.name
}

output "scheduler_role_arn" {
  description = "ARN da IAM Role usada pelo EventBridge Scheduler"
  value       = aws_iam_role.scheduler.arn
}

output "schedule_names" {
  description = "Nomes dos agendamentos criados no EventBridge Scheduler"
  value = [
    aws_scheduler_schedule.stop_ec2.name,
    aws_scheduler_schedule.stop_rds.name,
    aws_scheduler_schedule.start_rds.name,
    aws_scheduler_schedule.start_msg_ec2.name,
    aws_scheduler_schedule.start_app_ec2.name,
  ]
}
