module "networking" {
  source = "../../modules/networking"

  name               = "${var.project}-${var.environment}"
  vpc_cidr           = var.vpc_cidr
  public_subnet_cidr = var.public_subnet_cidr
  app_port           = var.app_port
  allowed_cidrs      = var.allowed_cidrs
}

module "compute" {
  source = "../../modules/compute"

  name               = "${var.project}-${var.environment}"
  environment        = var.environment
  subnet_id          = module.networking.public_subnet_id
  security_group_id  = module.networking.app_security_group_id
  app_port           = var.app_port
  instance_type      = var.instance_type
  root_volume_gb     = var.root_volume_gb
  app_image          = var.app_image
  log_level          = var.log_level
  log_retention_days = var.log_retention_days
}
