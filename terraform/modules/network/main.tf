variable "prefix" {
  type = string
}

variable "vpc_cidr" {
  type = string
}

data "aws_availability_zones" "available" {
  state = "available"

  filter {
    name   = "zone-type"
    values = ["availability-zone"]
  }
}

locals {
  zones = slice(sort(data.aws_availability_zones.available.names), 0, 2)
  subnets = {
    for pair in setproduct(["public", "app", "db"], ["0", "1"]) :
    join("-", pair) => {
      tier = pair[0]
      zone = local.zones[tonumber(pair[1])]
      cidr = cidrsubnet(var.vpc_cidr, 8, index(["public", "app", "db"], pair[0]) * 2 + tonumber(pair[1]))
    }
  }
  db_sources = {
    for name, subnet in local.subnets : name => subnet.cidr if subnet.tier != "public"
  }
}

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = var.prefix }
}

resource "aws_subnet" "tier" {
  for_each = local.subnets

  vpc_id            = aws_vpc.main.id
  availability_zone = each.value.zone
  cidr_block        = each.value.cidr
  tags              = { Name = "${var.prefix}-${each.key}" }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "${var.prefix}-igw" }
}

resource "aws_eip" "nat" {
  domain = "vpc"
  tags   = { Name = "${var.prefix}-nat-ip" }
}

resource "aws_nat_gateway" "main" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.tier["public-0"].id
  tags          = { Name = "${var.prefix}-nat" }

  depends_on = [aws_internet_gateway.main]
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "${var.prefix}-public" }

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }
}

resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "${var.prefix}-private" }

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.main.id
  }
}

resource "aws_route_table_association" "tier" {
  for_each = local.subnets

  subnet_id      = aws_subnet.tier[each.key].id
  route_table_id = each.value.tier == "public" ? aws_route_table.public.id : aws_route_table.private.id
}

resource "aws_network_acl" "db" {
  vpc_id     = aws_vpc.main.id
  subnet_ids = [for index in [0, 1] : aws_subnet.tier["db-${index}"].id]
  tags       = { Name = "${var.prefix}-db" }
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
  from_port      = 32768
  to_port        = 65535
}

resource "aws_network_acl_rule" "db_egress" {
  network_acl_id = aws_network_acl.db.id
  rule_number    = 100
  rule_action    = "allow"
  egress         = true
  protocol       = "-1"
  cidr_block     = "0.0.0.0/0"
}

output "vpc_id" {
  value = aws_vpc.main.id
}

output "availability_zones" {
  value = local.zones
}

output "public_subnets" {
  value = [for index in [0, 1] : aws_subnet.tier["public-${index}"].id]
}

output "app_subnets" {
  value = [for index in [0, 1] : aws_subnet.tier["app-${index}"].id]
}

output "db_subnets" {
  value = [for index in [0, 1] : aws_subnet.tier["db-${index}"].id]
}

output "app_cidrs" {
  value = [for index in [0, 1] : local.subnets["app-${index}"].cidr]
}

output "db_cidrs" {
  value = [for index in [0, 1] : local.subnets["db-${index}"].cidr]
}
