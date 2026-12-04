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

variable "subnet_cidrs" {
  type = list(string)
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

variable "bucket_arn" {
  type = string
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

variable "rpo_hours" {
  type = number
}

variable "rto_hours" {
  type = number
}

data "aws_partition" "current" {}

locals {
  roles       = { primary = 0, replica = 1 }
  hosts       = { for role, index in local.roles : role => cidrhost(var.subnet_cidrs[index], 10) }
  scripts_dir = "${path.module}/../../../scripts"
  secret_names = {
    admin       = "/${var.prefix}/database/admin"
    app_rw      = "/${var.prefix}/database/app-rw"
    app_ro      = "/${var.prefix}/database/app-ro"
    replication = "/${var.prefix}/database/replication"
    app-key     = "/${var.prefix}/database/app-key"
  }
}

resource "random_password" "database" {
  for_each = local.secret_names

  length           = each.key == "app-key" ? 48 : var.password_min_length
  special          = var.password_require_symbol
  override_special = "!#%+_"
  min_special      = var.password_require_symbol ? 1 : 0
  min_lower        = 1
  min_upper        = 1
  min_numeric      = 1
}

resource "aws_ssm_parameter" "secret" {
  for_each = local.secret_names

  name  = each.value
  type  = "SecureString"
  value = random_password.database[each.key].result
}

resource "aws_iam_role" "db" {
  for_each = local.roles

  name = "${var.prefix}-db-${each.key}"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Action = "sts:AssumeRole", Principal = { Service = "ec2.amazonaws.com" } }]
  })
}

resource "aws_iam_role_policy_attachment" "session_manager" {
  for_each = local.roles

  role       = aws_iam_role.db[each.key].name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "db" {
  for_each = local.roles

  role = aws_iam_role.db[each.key].name
  name = "${var.prefix}-db-${each.key}"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Deny"
        Action = ["ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath", "ssm:GetParameterHistory"]
        NotResource = [
          for key, parameter in aws_ssm_parameter.secret : parameter.arn
          if key == "replication" || (each.key == "primary" && key != "app-key")
        ]
      },
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject"]
        Resource = "${var.bucket_arn}/backups/*"
      }
    ]
  })
}

resource "aws_iam_instance_profile" "db" {
  for_each = local.roles

  name = "${var.prefix}-db-${each.key}"
  role = aws_iam_role.db[each.key].name

  depends_on = [aws_iam_role_policy_attachment.session_manager, aws_iam_role_policy.db]
}

resource "aws_ebs_volume" "data" {
  for_each = local.roles

  availability_zone = var.availability_zones[each.value]
  type              = "gp3"
  size              = 8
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
        PRIMARY_HOST            = local.hosts.primary
        REPLICA_HOST            = local.hosts.replica
        LOCAL_HOST              = local.hosts[each.key]
        APP_CIDRS               = join(" ", var.app_cidrs)
        BUCKET                  = var.bucket_name
        DB_ENGINE               = var.db_engine
        RPO_HOURS               = var.rpo_hours
        RTO_SECONDS             = ceil(var.rto_hours * 3600)
        PASSWORD_MIN_LENGTH     = var.password_min_length
        PASSWORD_REQUIRE_SYMBOL = var.password_require_symbol
        REPLICATION_PARAMETER   = aws_ssm_parameter.secret["replication"].name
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
    [file("${local.scripts_dir}/db-common.sh"), file("${local.scripts_dir}/db-${each.key}.sh")]
  )))

  iam_instance_profile {
    name = aws_iam_instance_profile.db[each.key].name
  }

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_type           = "gp3"
      volume_size           = 8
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
  private_ip                  = local.hosts[each.key]
  vpc_security_group_ids      = [var.security_group_id]
  associate_public_ip_address = false

  launch_template {
    id      = aws_launch_template.db[each.key].id
    version = aws_launch_template.db[each.key].latest_version
  }

  tags = { Name = "${var.prefix}-db-${each.key}", Engine = var.db_engine }

  lifecycle {
    replace_triggered_by = [aws_launch_template.db[each.key].latest_version]
  }
}

resource "aws_volume_attachment" "data" {
  for_each = local.roles

  device_name = "/dev/sdf"
  volume_id   = aws_ebs_volume.data[each.key].id
  instance_id = aws_instance.db[each.key].id
}

output "hosts" {
  value = local.hosts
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
