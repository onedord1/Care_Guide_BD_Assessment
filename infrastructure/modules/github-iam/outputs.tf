output "deploy_role_arns" {
  description = "ARN of the deploy role of each environment"
  value       = { for env, role in aws_iam_role.deploy : env => role.arn }
}

output "terraform_role_arns" {
  description = "ARN of the Terraform role of each environment"
  value       = { for env, role in aws_iam_role.terraform : env => role.arn }
}
