resource "aws_vpc_security_group_ingress_rule" "postgres_exporter" {
  security_group_id            = aws_security_group.tier["db"].id
  referenced_security_group_id = aws_security_group.tier["app"].id
  ip_protocol                  = "tcp"
  from_port                    = 9187
  to_port                      = 9187
  description                  = "Prometheus scraping PostgreSQL exporters"
}

resource "aws_vpc_security_group_egress_rule" "postgres_exporter" {
  security_group_id            = aws_security_group.tier["app"].id
  referenced_security_group_id = aws_security_group.tier["db"].id
  ip_protocol                  = "tcp"
  from_port                    = 9187
  to_port                      = 9187
  description                  = "Prometheus scraping PostgreSQL exporters"
}
