output "app_url" {
  value = "http://${module.compute.public_ip}:${var.app_port}"
}

output "instance_id" {
  value = module.compute.instance_id
}

output "log_group" {
  value = module.compute.log_group
}
