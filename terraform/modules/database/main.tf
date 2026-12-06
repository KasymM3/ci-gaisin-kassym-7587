variable "prefix" {
  type = string
}

variable "region" {
  type = string
}

variable "ami" {
  type = string
}

variable "subnet_ids" {
  type = list(string)
}

variable "hosts" {
  type = object({ primary = string, replica = string })
}

variable "app_cidrs" {
  type = list(string)
}

variable "availability_zones" {
  type = list(string)
}

variable "security_group_id" {
  type = string
}

variable "bucket_name" {
  type = string
}

variable "instance_profile_name" {
  type = string
}

variable "parameter_names" {
  type = map(string)
}

variable "db_engine" {
  type = string
}

variable "password_min_length" {
  type = number
}

variable "password_require_symbol" {
  type = bool
}

variable "backup_interval_hours" {
  type = number
}

variable "rto_hours" {
  type = number
}

locals {
  roles       = { primary = 0, replica = 1 }
  scripts_dir = "${path.module}/../../../scripts"
}

resource "random_password" "database" {
  for_each = var.parameter_names

  length           = each.key == "app-key" ? 48 : var.password_min_length
  special          = var.password_require_symbol
  override_special = "!#%+_"
  min_special      = var.password_require_symbol ? 1 : 0
  min_lower        = 1
  min_upper        = 1
  min_numeric      = 1
}

resource "aws_ssm_parameter" "secret" {
  for_each = var.parameter_names

  name  = each.value
  type  = "SecureString"
  tier  = "Standard"
  value = random_password.database[each.key].result
}

resource "aws_ebs_volume" "data" {
  for_each = local.roles

  availability_zone = var.availability_zones[each.value]
  type              = "gp3"
  size              = 10
  encrypted         = true
  tags = {
    Name          = "${var.prefix}-${each.key}-data"
    SnapshotGroup = "${var.prefix}-${var.db_engine}"
  }
}

resource "aws_launch_template" "db" {
  for_each = local.roles

  name          = "${var.prefix}-db-${each.key}"
  image_id      = var.ami
  instance_type = "t4g.micro"
  user_data = base64gzip(join("\n", concat(
    ["#!/usr/bin/env bash", "set -euo pipefail", "umask 077"],
    [
      for key, value in {
        AWS_DEFAULT_REGION      = var.region
        VOLUME_ID               = aws_ebs_volume.data[each.key].id
        PRIMARY_HOST            = var.hosts.primary
        REPLICA_HOST            = var.hosts.replica
        LOCAL_HOST              = var.hosts[each.key]
        APP_CIDRS               = join(" ", var.app_cidrs)
        BUCKET                  = var.bucket_name
        DB_ENGINE               = var.db_engine
        BACKUP_INTERVAL_HOURS   = var.backup_interval_hours
        RTO_SECONDS             = ceil(var.rto_hours * 3600)
        PASSWORD_MIN_LENGTH     = var.password_min_length
        PASSWORD_REQUIRE_SYMBOL = var.password_require_symbol
        REPLICATION_PARAMETER   = aws_ssm_parameter.secret["replication"].name
        RESOURCE_PREFIX         = var.prefix
        ADMIN_PARAMETER         = aws_ssm_parameter.secret["admin"].name
        APP_RW_PARAMETER        = aws_ssm_parameter.secret["app_rw"].name
        APP_RO_PARAMETER        = aws_ssm_parameter.secret["app_ro"].name
      } : "export ${key}='${value}'"
    ],
    [
      "install -d -m 0700 /opt/campus",
      "cat > /opt/campus/roles.sql <<'SQL'\n\\getenv admin_pw ADMIN_PASSWORD\n\\getenv rw_pw APP_RW_PASSWORD\n\\getenv ro_pw APP_RO_PASSWORD\n${file("${path.module}/../../../app/sql/postgres_roles.sql")}\nSQL",
      "cat > /opt/campus/backup.sh <<'BACKUP'\n${file("${local.scripts_dir}/backup.sh")}\nBACKUP",
      "cat > /opt/campus/restore.sh <<'RESTORE'\n${file("${local.scripts_dir}/restore.sh")}\nRESTORE",
      "cat > /opt/campus/failover.sh <<'FAILOVER'\n${file("${local.scripts_dir}/failover.sh")}\nFAILOVER",
      "chmod 0700 /opt/campus/*.sh"
    ],
    [
      file("${local.scripts_dir}/db-common.sh"),
      file("${local.scripts_dir}/db-monitoring.sh"),
      file("${local.scripts_dir}/db-${each.key}.sh"),
      "configure_db_monitoring",
    ]
  )))

  iam_instance_profile {
    name = var.instance_profile_name
  }

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_type           = "gp3"
      volume_size           = 10
      encrypted             = true
      delete_on_termination = true
    }
  }

  credit_specification {
    cpu_credits = "standard"
  }
}

resource "aws_instance" "db" {
  for_each = local.roles

  subnet_id                   = var.subnet_ids[each.value]
  private_ip                  = var.hosts[each.key]
  vpc_security_group_ids      = [var.security_group_id]
  associate_public_ip_address = false

  launch_template {
    id      = aws_launch_template.db[each.key].id
    version = aws_launch_template.db[each.key].latest_version
  }

  tags = { Name = "${var.prefix}-db-${each.key}", Engine = var.db_engine }

  lifecycle {
    replace_triggered_by = [aws_launch_template.db[each.key].latest_version]
    # EC2 reports the inherited script on the instance; the launch template owns it.
    ignore_changes = [user_data]
  }
}

resource "aws_volume_attachment" "data" {
  for_each = local.roles

  device_name = "/dev/sdf"
  volume_id   = aws_ebs_volume.data[each.key].id
  instance_id = aws_instance.db[each.key].id
}

output "hosts" {
  value = var.hosts
}

output "instance_ids" {
  value = { for role, instance in aws_instance.db : role => instance.id }
}

output "app_password_parameter" {
  value = aws_ssm_parameter.secret["app_rw"].name
}

output "app_key_parameter" {
  value = aws_ssm_parameter.secret["app-key"].name
}
