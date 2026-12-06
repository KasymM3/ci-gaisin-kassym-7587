output "lb_sg_id" {
  value = aws_security_group.tier["lb"].id
}

output "app_sg_id" {
  value = aws_security_group.tier["app"].id
}

output "k3s_server_sg_id" {
  value = aws_security_group.tier["k3s-server"].id
}

output "db_sg_id" {
  value = aws_security_group.tier["db"].id
}
