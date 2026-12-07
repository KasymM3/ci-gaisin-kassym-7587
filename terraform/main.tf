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
  prefix                = var.resource_prefix
  ingress_node_port     = 30080
  join_token_name       = "/${local.prefix}/k3s/token"
  backup_interval_hours = max(1, floor(var.rpo_hours / 2))

  database_hosts = {
    primary = cidrhost(module.network.db_cidrs[0], 10)
    replica = cidrhost(module.network.db_cidrs[1], 10)
  }

  database_parameter_names = {
    admin       = "/${local.prefix}/db/admin"
    app_rw      = "/${local.prefix}/db/app-rw"
    app_ro      = "/${local.prefix}/db/app-ro"
    replication = "/${local.prefix}/db/replication"
    app-key     = "/${local.prefix}/app/secret-key"
  }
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
  bucket_name           = var.storage_bucket_name
  backup_retention_days = var.backup_retention_days
  backup_interval_hours = local.backup_interval_hours
  snapshot_role_arn     = module.iam.snapshot_role_arn
}

module "iam" {
  source                     = "./modules/iam"
  prefix                     = local.prefix
  region                     = var.region
  bucket_arn                 = module.storage.bucket_arn
  image_repository_arn       = module.storage.image_repository_arn
  join_token_name            = local.join_token_name
  database_parameter_names   = local.database_parameter_names
  database_primary_ip        = local.database_hosts.primary
  vpc_id                     = module.network.vpc_id
  github_oidc_subject_prefix = var.github_oidc_subject_prefix
  github_branch              = var.github_branch
  github_oidc_provider_arn   = var.github_oidc_provider_arn
}

module "loadbalancer" {
  source            = "./modules/loadbalancer"
  prefix            = local.prefix
  vpc_id            = module.network.vpc_id
  public_subnets    = module.network.public_subnets
  security_group_id = module.security.lb_sg_id
  ingress_node_port = local.ingress_node_port
}

module "cluster" {
  source                   = "./modules/cluster"
  prefix                   = local.prefix
  region                   = var.region
  ami                      = nonsensitive(data.aws_ssm_parameter.ami.value)
  security_group_id        = module.security.app_sg_id
  server_security_group_id = module.security.k3s_server_sg_id
  subnet_ids               = module.network.app_subnets
  server_ip                = cidrhost(module.network.app_cidrs[0], 10)
  join_token_name          = local.join_token_name
  server_profile_name      = module.iam.k3s_server_profile_name
  agent_profile_name       = module.iam.k3s_agent_profile_name
  target_group_arn         = module.loadbalancer.target_group_arn
  ingress_node_port        = local.ingress_node_port
  cluster                  = var.cluster
  traffic_pattern          = var.traffic_pattern
  scale_cpu_pct            = max(1, var.alert_cpu_pct - 10)

  depends_on = [module.network, module.security]
}

module "database" {
  source                  = "./modules/database"
  prefix                  = local.prefix
  region                  = var.region
  ami                     = nonsensitive(data.aws_ssm_parameter.ami.value)
  subnet_ids              = module.network.db_subnets
  hosts                   = local.database_hosts
  app_cidrs               = module.network.app_cidrs
  availability_zones      = module.network.availability_zones
  security_group_id       = module.security.db_sg_id
  bucket_name             = module.storage.bucket_name
  instance_profile_name   = module.iam.db_profile_name
  parameter_names         = local.database_parameter_names
  db_engine               = var.db_engine
  password_min_length     = var.password_min_length
  password_require_symbol = var.password_require_symbol
  backup_interval_hours   = local.backup_interval_hours
  rto_hours               = var.rto_hours

  depends_on = [module.network, module.security]
}

module "monitoring" {
  source                        = "./modules/monitoring"
  prefix                        = local.prefix
  region                        = var.region
  database_instance_ids         = module.database.instance_ids
  database_hosts                = module.database.hosts
  kubernetes_server_instance_id = module.cluster.server_instance_id
  worker_asg                    = module.cluster.worker_asg
  lb_arn_suffix                 = module.loadbalancer.lb_arn_suffix
  target_arn_suffix             = module.loadbalancer.target_arn_suffix
  alert_cpu_pct                 = var.alert_cpu_pct
  alert_5xx_per_min             = var.alert_5xx_per_min
  monthly_budget_usd            = var.monthly_budget_usd
  notification_email            = var.notification_email
}
