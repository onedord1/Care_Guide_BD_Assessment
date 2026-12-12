output "instance_id" {
  description = "ID of the instance"
  value       = aws_instance.app.id
}

output "public_ip" {
  description = "Public IP of the instance"
  value       = aws_instance.app.public_ip
}

output "log_group" {
  description = "CloudWatch log group of the app"
  value       = aws_cloudwatch_log_group.app.name
}

output "deploy_document" {
  description = "SSM document the pipeline uses to deploy"
  value       = aws_ssm_document.deploy.name
}
