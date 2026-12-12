output "deploy_role_arns" {
  description = "Set as AWS_DEPLOY_ROLE_ARN in each GitHub environment"
  value       = module.github_iam.deploy_role_arns
}

output "terraform_role_arns" {
  description = "Set as AWS_TERRAFORM_ROLE_ARN in each GitHub environment"
  value       = module.github_iam.terraform_role_arns
}
