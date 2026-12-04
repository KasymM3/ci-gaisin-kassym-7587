provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project = var.resource_prefix
    }
  }
}

data "aws_ssm_parameter" "ami" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-6.1-arm64"
}

locals {
  prefix            = var.resource_prefix
  ingress_node_port = 30080
}

module "network" {
  source   = "./modules/network"
  prefix   = local.prefix
  vpc_cidr = var.vpc_cidr
}

module "security" {
  source            = "./modules/security"
  prefix            = local.prefix
  vpc_id            = module.network.vpc_id
  ingress_node_port = local.ingress_node_port
}

module "storage" {
  source                = "./modules/storage"
  prefix                = local.prefix
  backup_retention_days = var.backup_retention_days
  rpo_hours             = var.rpo_hours
}

module "loadbalancer" {
  source            = "./modules/loadbalancer"
  prefix            = local.prefix
  vpc_id            = module.network.vpc_id
  public_subnets    = module.network.public_subnets
  security_group_id = module.security.lb_group_id
  ingress_node_port = local.ingress_node_port
}

module "cluster" {
  source               = "./modules/cluster"
  prefix               = local.prefix
  region               = var.region
  ami                  = nonsensitive(data.aws_ssm_parameter.ami.value)
  security_group_id    = module.security.cluster_group_id
  subnet_ids           = module.network.app_subnets
  server_ip            = cidrhost(module.network.app_cidrs[0], 10)
  bucket_arn           = module.storage.bucket_arn
  image_repository_arn = module.storage.image_repository_arn
  target_group_arn     = module.loadbalancer.target_group_arn
  ingress_node_port    = local.ingress_node_port
  cluster              = var.cluster
  traffic_pattern      = var.traffic_pattern
  scale_cpu_pct        = max(1, var.alert_cpu_pct - 10)

  depends_on = [module.network]
}

module "database" {
  source                  = "./modules/database"
  prefix                  = local.prefix
  region                  = var.region
  ami                     = nonsensitive(data.aws_ssm_parameter.ami.value)
  subnet_ids              = module.network.db_subnets
  subnet_cidrs            = module.network.db_cidrs
  app_cidrs               = module.network.app_cidrs
  availability_zones      = module.network.availability_zones
  security_group_id       = module.security.db_group_id
  bucket_name             = module.storage.bucket_name
  bucket_arn              = module.storage.bucket_arn
  db_engine               = var.db_engine
  password_min_length     = var.password_min_length
  password_require_symbol = var.password_require_symbol
  rpo_hours               = var.rpo_hours
  rto_hours               = var.rto_hours

  depends_on = [module.network]
}

module "monitoring" {
  source             = "./modules/monitoring"
  prefix             = local.prefix
  worker_asg         = module.cluster.worker_asg
  lb_arn_suffix      = module.loadbalancer.lb_arn_suffix
  target_arn_suffix  = module.loadbalancer.target_arn_suffix
  alert_cpu_pct      = var.alert_cpu_pct
  alert_5xx_per_min  = var.alert_5xx_per_min
  monthly_budget_usd = var.monthly_budget_usd
  notification_email = var.notification_email
}
