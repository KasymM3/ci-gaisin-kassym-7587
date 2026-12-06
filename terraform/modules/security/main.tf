locals {
  k3s_peer_ports = {
    flannel = { protocol = "udp", port = 8472 }
    kubelet = { protocol = "tcp", port = 10250 }
  }
}

resource "aws_security_group" "tier" {
  for_each = {
    lb         = "Load balancer"
    app        = "Application and k3s nodes"
    k3s-server = "K3s control plane"
    db         = "PostgreSQL"
  }

  name        = "${var.prefix}-${each.key}-sg"
  description = each.value
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.prefix}-${each.key}-sg" }
}

resource "aws_vpc_security_group_ingress_rule" "public_http" {
  security_group_id = aws_security_group.tier["lb"].id
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_ingress_rule" "public_https" {
  security_group_id = aws_security_group.tier["lb"].id
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "lb_to_app" {
  security_group_id            = aws_security_group.tier["lb"].id
  referenced_security_group_id = aws_security_group.tier["app"].id
  ip_protocol                  = "tcp"
  from_port                    = var.ingress_node_port
  to_port                      = var.ingress_node_port
}

resource "aws_vpc_security_group_ingress_rule" "node_port" {
  security_group_id            = aws_security_group.tier["app"].id
  referenced_security_group_id = aws_security_group.tier["lb"].id
  ip_protocol                  = "tcp"
  from_port                    = var.ingress_node_port
  to_port                      = var.ingress_node_port
}

resource "aws_vpc_security_group_ingress_rule" "k3s" {
  for_each = local.k3s_peer_ports

  security_group_id            = aws_security_group.tier["app"].id
  referenced_security_group_id = aws_security_group.tier["app"].id
  ip_protocol                  = each.value.protocol
  from_port                    = each.value.port
  to_port                      = each.value.port
}

resource "aws_vpc_security_group_ingress_rule" "k3s_api" {
  for_each = toset(["app", "k3s-server"])

  security_group_id            = aws_security_group.tier["k3s-server"].id
  referenced_security_group_id = aws_security_group.tier[each.key].id
  ip_protocol                  = "tcp"
  from_port                    = 6443
  to_port                      = 6443
}

resource "aws_vpc_security_group_ingress_rule" "postgres" {
  for_each = toset(["app", "db"])

  security_group_id            = aws_security_group.tier["db"].id
  referenced_security_group_id = aws_security_group.tier[each.key].id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_vpc_security_group_egress_rule" "private_https" {
  for_each = toset(["app", "db"])

  security_group_id = aws_security_group.tier[each.key].id
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "postgres" {
  for_each = toset(["app", "db"])

  security_group_id            = aws_security_group.tier[each.key].id
  referenced_security_group_id = aws_security_group.tier["db"].id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_vpc_security_group_egress_rule" "k3s" {
  for_each = local.k3s_peer_ports

  security_group_id            = aws_security_group.tier["app"].id
  referenced_security_group_id = aws_security_group.tier["app"].id
  ip_protocol                  = each.value.protocol
  from_port                    = each.value.port
  to_port                      = each.value.port
}

resource "aws_vpc_security_group_egress_rule" "k3s_api" {
  security_group_id            = aws_security_group.tier["app"].id
  referenced_security_group_id = aws_security_group.tier["k3s-server"].id
  ip_protocol                  = "tcp"
  from_port                    = 6443
  to_port                      = 6443
}
