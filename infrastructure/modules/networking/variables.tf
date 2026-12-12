variable "name" {
  description = "Prefix for resource names"
  type        = string
}

variable "vpc_cidr" {
  description = "Address range of the VPC"
  type        = string
}

variable "public_subnet_cidr" {
  description = "Address range of the public subnet, inside vpc_cidr"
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
