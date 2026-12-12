output "vpc_id" {
  description = "ID of the VPC"
  value       = aws_vpc.this.id
}

output "public_subnet_id" {
  description = "ID of the public subnet"
  value       = aws_subnet.public.id

  depends_on = [
    aws_route_table_association.public,
    aws_vpc_security_group_egress_rule.https,
  ]
}

output "app_security_group_id" {
  description = "ID of the security group for the app"
  value       = aws_security_group.app.id
}
