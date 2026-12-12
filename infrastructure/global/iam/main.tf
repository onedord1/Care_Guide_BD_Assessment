# Run once per AWS account by an administrator, before any workflow. It has its own
# state, because GitHub cannot log in to AWS until these roles exist, and destroying
# an environment must not remove the roles of the others.
module "github_iam" {
  source = "../../modules/github-iam"

  aws_region           = var.aws_region
  project              = var.project
  environments         = var.environments
  state_bucket         = var.state_bucket
  github_subject       = var.github_subject
  create_oidc_provider = var.create_oidc_provider
}
