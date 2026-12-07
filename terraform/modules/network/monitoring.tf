resource "aws_network_acl_rule" "postgres_exporter" {
  for_each = { for name, subnet in local.subnets : name => subnet.cidr if subnet.tier == "app" }

  network_acl_id = aws_network_acl.db.id
  rule_number    = 110 + index(local.zone_suffixes, trimprefix(each.key, "app-"))
  rule_action    = "allow"
  protocol       = "tcp"
  cidr_block     = each.value
  from_port      = 9187
  to_port        = 9187
}
