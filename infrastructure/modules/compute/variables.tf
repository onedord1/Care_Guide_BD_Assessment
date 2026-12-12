variable "name" {
  description = "Prefix for resource names"
  type        = string
}

variable "environment" {
  description = "Environment name, passed to the app"
  type        = string
}

variable "subnet_id" {
  description = "Subnet for the instance"
  type        = string
}

variable "security_group_id" {
  description = "Security group for the instance"
  type        = string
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
  description = "Image started at first boot; later versions come from the pipeline"
  type        = string
}

variable "app_port" {
  description = "Port the app is published on"
  type        = number
}

variable "log_level" {
  description = "App log level: debug, info, warn or error"
  type        = string
}

variable "log_retention_days" {
  description = "How long CloudWatch keeps the app logs"
  type        = number
}
