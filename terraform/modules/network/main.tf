variable "prefix" {
  type = string
}

variable "vpc_cidr" {
  type = string
}

locals {
  zones         = ["us-east-1a", "us-east-1b"]
  zone_suffixes = ["a", "b"]
  project_tags  = { Project = var.prefix }

  subnets = {
    public-a = { tier = "public", zone = local.zones[0], cidr = cidrsubnet(var.vpc_cidr, 8, 1) }
    public-b = { tier = "public", zone = local.zones[1], cidr = cidrsubnet(var.vpc_cidr, 8, 2) }
    app-a    = { tier = "app", zone = local.zones[0], cidr = cidrsubnet(var.vpc_cidr, 8, 11) }
    app-b    = { tier = "app", zone = local.zones[1], cidr = cidrsubnet(var.vpc_cidr, 8, 12) }
    db-a     = { tier = "db", zone = local.zones[0], cidr = cidrsubnet(var.vpc_cidr, 8, 21) }
    db-b     = { tier = "db", zone = local.zones[1], cidr = cidrsubnet(var.vpc_cidr, 8, 22) }
  }

  db_sources = {
    for name, subnet in local.subnets : name => subnet.cidr if contains(["app", "db"], subnet.tier)
  }

  db_cidrs = {
    for name, subnet in local.subnets : name => subnet.cidr if subnet.tier == "db"
  }

  ephemeral_ports = { from = 32768, to = 65535 }
}

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = merge(local.project_tags, { Name = "${var.prefix}-vpc" })
}

resource "aws_subnet" "tier" {
  for_each = local.subnets

  vpc_id            = aws_vpc.main.id
  availability_zone = each.value.zone
  cidr_block        = each.value.cidr
  tags              = merge(local.project_tags, { Name = "${var.prefix}-${each.key}" })
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
  tags   = merge(local.project_tags, { Name = "${var.prefix}-igw" })
}

resource "aws_eip" "nat" {
  domain = "vpc"
  tags   = merge(local.project_tags, { Name = "${var.prefix}-nat-ip" })
}

resource "aws_nat_gateway" "main" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.tier["public-a"].id
  tags          = merge(local.project_tags, { Name = "${var.prefix}-nat" })

  depends_on = [aws_internet_gateway.main]
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id
  tags   = merge(local.project_tags, { Name = "${var.prefix}-public" })

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }
}

resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id
  tags   = merge(local.project_tags, { Name = "${var.prefix}-app-rt" })

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.main.id
  }
}

resource "aws_route_table" "db" {
  vpc_id = aws_vpc.main.id
  tags   = merge(local.project_tags, { Name = "${var.prefix}-db-rt" })

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.main.id
  }
}

resource "aws_route_table_association" "tier" {
  for_each = local.subnets

  subnet_id = aws_subnet.tier[each.key].id
  route_table_id = {
    public = aws_route_table.public.id
    app    = aws_route_table.private.id
    db     = aws_route_table.db.id
  }[each.value.tier]
}

resource "aws_network_acl" "db" {
  vpc_id     = aws_vpc.main.id
  subnet_ids = [for suffix in local.zone_suffixes : aws_subnet.tier["db-${suffix}"].id]
  tags       = merge(local.project_tags, { Name = "${var.prefix}-db-acl" })
}

resource "aws_network_acl_rule" "postgres" {
  for_each = local.db_sources

  network_acl_id = aws_network_acl.db.id
  rule_number    = 100 + index(sort(keys(local.db_sources)), each.key)
  rule_action    = "allow"
  protocol       = "tcp"
  cidr_block     = each.value
  from_port      = 5432
  to_port        = 5432
}

resource "aws_network_acl_rule" "db_return_traffic" {
  network_acl_id = aws_network_acl.db.id
  rule_number    = 200
  rule_action    = "allow"
  protocol       = "tcp"
  cidr_block     = "0.0.0.0/0"
  from_port      = local.ephemeral_ports.from
  to_port        = local.ephemeral_ports.to
}

resource "aws_network_acl_rule" "db_egress" {
  network_acl_id = aws_network_acl.db.id
  rule_number    = 100
  rule_action    = "allow"
  egress         = true
  protocol       = "tcp"
  cidr_block     = "0.0.0.0/0"
  from_port      = 443
  to_port        = 443
}

resource "aws_network_acl_rule" "db_replication" {
  for_each = local.db_cidrs

  network_acl_id = aws_network_acl.db.id
  rule_number    = 110 + index(sort(keys(local.db_cidrs)), each.key)
  rule_action    = "allow"
  egress         = true
  protocol       = "tcp"
  cidr_block     = each.value
  from_port      = 5432
  to_port        = 5432
}

resource "aws_network_acl_rule" "postgres_return_traffic" {
  for_each = local.db_sources

  network_acl_id = aws_network_acl.db.id
  rule_number    = 130 + index(sort(keys(local.db_sources)), each.key)
  rule_action    = "allow"
  egress         = true
  protocol       = "tcp"
  cidr_block     = each.value
  from_port      = local.ephemeral_ports.from
  to_port        = local.ephemeral_ports.to
}

# Flannel masquerading can select source ports below the host ephemeral range.
resource "aws_network_acl_rule" "pod_postgres_return_traffic" {
  for_each = { for name, subnet in local.subnets : name => subnet.cidr if subnet.tier == "app" }

  network_acl_id = aws_network_acl.db.id
  rule_number    = 140 + index(local.zone_suffixes, trimprefix(each.key, "app-"))
  rule_action    = "allow"
  egress         = true
  protocol       = "tcp"
  cidr_block     = each.value
  from_port      = 1024
  to_port        = local.ephemeral_ports.from - 1
}

output "vpc_id" {
  value = aws_vpc.main.id
}

output "availability_zones" {
  value = local.zones
}

output "public_subnets" {
  value = [for suffix in local.zone_suffixes : aws_subnet.tier["public-${suffix}"].id]
}

output "app_subnets" {
  value = [for suffix in local.zone_suffixes : aws_subnet.tier["app-${suffix}"].id]
}

output "db_subnets" {
  value = [for suffix in local.zone_suffixes : aws_subnet.tier["db-${suffix}"].id]
}

output "app_cidrs" {
  value = [for suffix in local.zone_suffixes : local.subnets["app-${suffix}"].cidr]
}

output "db_cidrs" {
  value = [for suffix in local.zone_suffixes : local.subnets["db-${suffix}"].cidr]
}
