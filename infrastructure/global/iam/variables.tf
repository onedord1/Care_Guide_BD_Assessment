variable "aws_region" {
  description = "AWS region"
  type        = string
}

variable "project" {
  description = "Project name, used in names and tags"
  type        = string
}

variable "environments" {
  description = "Environments that get a deploy and a Terraform role"
  type        = list(string)
}

variable "state_bucket" {
  description = "S3 bucket with the Terraform state"
  type        = string
}

variable "github_subject" {
  description = <<-EOT
    Start of the OIDC subject GitHub sends for this repository. Repositories created
    since mid-2026 include numeric IDs: repo:OWNER@OWNER_ID/REPO@REPO_ID
  EOT
  type        = string
}

variable "create_oidc_provider" {
  description = "Set to false if the AWS account already has the GitHub OIDC provider"
  type        = bool
}
