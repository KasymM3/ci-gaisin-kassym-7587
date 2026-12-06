output "app_url" {
  value = module.loadbalancer.url
}

output "image_repository" {
  value = module.storage.image_repository_url
}

output "storage_bucket_name" {
  value = module.storage.bucket_name
}

output "github_deploy_role_arn" {
  value = module.iam.github_deploy_role_arn
}

output "k3s_server_instance_id" {
  value = module.cluster.server_instance_id
}

output "database_instance_ids" {
  value = module.database.instance_ids
}

output "database_hosts" {
  value = module.database.hosts
}

output "recovery_objectives" {
  value = {
    rpo_hours = var.rpo_hours
    rto_hours = var.rto_hours
  }
}

output "kubernetes_settings" {
  description = "Non-secret settings consumed by scripts/deploy.sh."
  value = {
    config_map = merge(
      {
        APP_NAME                = var.theme
        AWS_DEFAULT_REGION      = var.region
        BUCKET                  = module.storage.bucket_name
        STORAGE_BACKEND         = "s3"
        DB_URL                  = format("%s+psycopg://app_rw:$%s@%s:5432/campus?sslmode=require", var.db_engine, "{DB_PASSWORD}", module.database.hosts.primary)
        PASSWORD_MIN_LENGTH     = tostring(var.password_min_length)
        PASSWORD_REQUIRE_SYMBOL = tostring(var.password_require_symbol)
      },
      var.clickhouse_required ? {} : { CLICKHOUSE_URL = "" }
    )
    hpa_cpu_target   = var.hpa_cpu_target
    image_repository = module.storage.image_repository_url
    project          = local.prefix
    secret_paths = {
      db_password = module.database.app_password_parameter
      secret_key  = module.database.app_key_parameter
    }
  }
}

output "alb_certificate_pem" {
  description = "Public ALB certificate used to verify HTTPS from CI."
  value       = module.loadbalancer.certificate_pem
}
