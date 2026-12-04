variable "prefix" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "ingress_node_port" {
  type = number
}

resource "aws_security_group" "tier" {
  for_each = toset(["lb", "cluster", "db"])

  name   = "${var.prefix}-${each.key}"
  vpc_id = var.vpc_id
  tags   = { Name = "${var.prefix}-${each.key}" }
}

resource "aws_vpc_security_group_ingress_rule" "public_http" {
  security_group_id = aws_security_group.tier["lb"].id
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "lb_to_cluster" {
  security_group_id            = aws_security_group.tier["lb"].id
  referenced_security_group_id = aws_security_group.tier["cluster"].id
  ip_protocol                  = "tcp"
  from_port                    = var.ingress_node_port
  to_port                      = var.ingress_node_port
}

resource "aws_vpc_security_group_ingress_rule" "node_port" {
  security_group_id            = aws_security_group.tier["cluster"].id
  referenced_security_group_id = aws_security_group.tier["lb"].id
  ip_protocol                  = "tcp"
  from_port                    = var.ingress_node_port
  to_port                      = var.ingress_node_port
}

resource "aws_vpc_security_group_ingress_rule" "k3s" {
  for_each = {
    api     = { protocol = "tcp", port = 6443 }
    flannel = { protocol = "udp", port = 8472 }
    kubelet = { protocol = "tcp", port = 10250 }
  }

  security_group_id            = aws_security_group.tier["cluster"].id
  referenced_security_group_id = aws_security_group.tier["cluster"].id
  ip_protocol                  = each.value.protocol
  from_port                    = each.value.port
  to_port                      = each.value.port
}

resource "aws_vpc_security_group_ingress_rule" "postgres" {
  for_each = toset(["cluster", "db"])

  security_group_id            = aws_security_group.tier["db"].id
  referenced_security_group_id = aws_security_group.tier[each.key].id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_vpc_security_group_egress_rule" "private_https" {
  for_each = toset(["cluster", "db"])

  security_group_id = aws_security_group.tier[each.key].id
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "postgres" {
  for_each = toset(["cluster", "db"])

  security_group_id            = aws_security_group.tier[each.key].id
  referenced_security_group_id = aws_security_group.tier["db"].id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_vpc_security_group_egress_rule" "k3s" {
  for_each                     = aws_vpc_security_group_ingress_rule.k3s
  security_group_id            = aws_security_group.tier["cluster"].id
  referenced_security_group_id = aws_security_group.tier["cluster"].id
  ip_protocol                  = each.value.ip_protocol
  from_port                    = each.value.from_port
  to_port                      = each.value.to_port
}

output "lb_group_id" {
  value = aws_security_group.tier["lb"].id
}

output "cluster_group_id" {
  value = aws_security_group.tier["cluster"].id
}

output "db_group_id" {
  value = aws_security_group.tier["db"].id
}
