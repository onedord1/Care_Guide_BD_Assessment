variable "aws_region" {
  description = "AWS region"
  type        = string
}

variable "project" {
  description = "Project name, used in names and tags"
  type        = string
}

variable "environment" {
  description = "Environment name: dev, staging or prod"
  type        = string
}

variable "vpc_cidr" {
  description = "Address range of the VPC"
  type        = string
}

variable "public_subnet_cidr" {
  description = "Address range of the public subnet"
  type        = string
}

variable "app_port" {
  description = "Port the app is reachable on"
  type        = number
}

variable "allowed_cidrs" {
  description = "Address ranges that may reach the app"
  type        = list(string)
}

variable "instance_type" {
  description = "EC2 instance type, x86 or ARM"
  type        = string
}

variable "root_volume_gb" {
  description = "Root disk size in GB"
  type        = number
}

variable "app_image" {
  description = "Image started at first boot"
  type        = string
}

variable "log_level" {
  description = "App log level"
  type        = string
}

variable "log_retention_days" {
  description = "How long CloudWatch keeps the app logs"
  type        = number
}
