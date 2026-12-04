variable "prefix" {
  type = string
}

variable "region" {
  type = string
}

variable "ami" {
  type = string
}

variable "security_group_id" {
  type = string
}

variable "subnet_ids" {
  type = list(string)
}

variable "server_ip" {
  type = string
}

variable "bucket_arn" {
  type = string
}

variable "image_repository_arn" {
  type = string
}

variable "target_group_arn" {
  type = string
}

variable "ingress_node_port" {
  type = number
}

variable "cluster" {
  type = string
}

variable "traffic_pattern" {
  type = string
}

variable "scale_cpu_pct" {
  type = number
}

data "aws_partition" "current" {}

locals {
  roles       = toset(["server", "worker"])
  scripts_dir = "${path.module}/../../../scripts"
  k3s_version = "v1.34.11+k3s1"
  node_warmup = var.traffic_pattern == "steady" ? 180 : 90
  server_environment = {
    AWS_DEFAULT_REGION = var.region
    TOKEN_PARAMETER    = aws_ssm_parameter.agent_token.name
    K3S_VERSION        = local.k3s_version
    INGRESS_NODE_PORT  = var.ingress_node_port
  }
  worker_environment = {
    AWS_DEFAULT_REGION = var.region
    TOKEN_PARAMETER    = aws_ssm_parameter.agent_token.name
    K3S_VERSION        = local.k3s_version
    K3S_URL            = "https://${aws_instance.server.private_ip}:6443"
  }
}

resource "aws_ssm_parameter" "agent_token" {
  name  = "/${var.prefix}/k3s/agent-token"
  type  = "SecureString"
  value = "pending"

  # The server publishes the secure token after its CA is created.
  lifecycle {
    ignore_changes = [value]
  }
}

resource "aws_iam_role" "nodes" {
  for_each = local.roles

  name = "${var.prefix}-${each.key}"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Action = "sts:AssumeRole", Principal = { Service = "ec2.amazonaws.com" } }]
  })
}

resource "aws_iam_role_policy_attachment" "session_manager" {
  for_each = local.roles

  role       = aws_iam_role.nodes[each.key].name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "server_token" {
  role = aws_iam_role.nodes["server"].name
  name = "${var.prefix}-publish-agent-token"
  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Action = "ssm:PutParameter", Resource = aws_ssm_parameter.agent_token.arn }]
  })
}

resource "aws_iam_role_policy" "worker" {
  role = aws_iam_role.nodes["worker"].name
  name = "${var.prefix}-worker-application"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = "ssm:GetParameter", Resource = aws_ssm_parameter.agent_token.arn },
      { Effect = "Allow", Action = "s3:ListBucket", Resource = var.bucket_arn },
      { Effect = "Allow", Action = ["s3:GetObject", "s3:PutObject"], Resource = "${var.bucket_arn}/items/*" },
      { Effect = "Allow", Action = "ecr:GetAuthorizationToken", Resource = "*" },
      {
        Effect   = "Allow"
        Action   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
        Resource = var.image_repository_arn
      },
    ]
  })
}

# Restrict the Parameter Store read permissions from the SSM managed policy.
resource "aws_iam_role_policy" "parameter_access" {
  for_each = local.roles

  role = aws_iam_role.nodes[each.key].name
  name = "${var.prefix}-restrict-parameter-reads"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect      = "Deny"
        Action      = ["ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath", "ssm:GetParameterHistory"]
        NotResource = aws_ssm_parameter.agent_token.arn
      }
    ]
  })
}

resource "aws_iam_instance_profile" "nodes" {
  for_each = local.roles

  name = "${var.prefix}-${each.key}"
  role = aws_iam_role.nodes[each.key].name

  depends_on = [aws_iam_role_policy_attachment.session_manager, aws_iam_role_policy.server_token, aws_iam_role_policy.worker, aws_iam_role_policy.parameter_access]
}

resource "aws_launch_template" "server" {
  name          = "${var.prefix}-k3s-server"
  image_id      = var.ami
  instance_type = "t4g.small"
  user_data = base64encode(join("\n", concat(
    ["#!/usr/bin/env bash", "set -euo pipefail"],
    [for key, value in local.server_environment : "export ${key}='${value}'"],
    [file("${local.scripts_dir}/k3s-server.sh")]
  )))

  iam_instance_profile {
    name = aws_iam_instance_profile.nodes["server"].name
  }

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_type           = "gp3"
      volume_size           = 12
      encrypted             = true
      delete_on_termination = true
    }
  }

  credit_specification {
    cpu_credits = "standard"
  }
}

resource "aws_instance" "server" {
  subnet_id                   = var.subnet_ids[0]
  private_ip                  = var.server_ip
  vpc_security_group_ids      = [var.security_group_id]
  associate_public_ip_address = false

  launch_template {
    id      = aws_launch_template.server.id
    version = aws_launch_template.server.latest_version
  }

  tags = { Name = "${var.prefix}-k3s-server", Cluster = var.cluster }

  lifecycle {
    replace_triggered_by = [aws_launch_template.server.latest_version]
  }
}

resource "aws_launch_template" "worker" {
  name                   = "${var.prefix}-k3s-worker"
  image_id               = var.ami
  instance_type          = "t4g.small"
  vpc_security_group_ids = [var.security_group_id]
  user_data = base64encode(join("\n", concat(
    ["#!/usr/bin/env bash", "set -euo pipefail", "# k3s server: ${aws_instance.server.id}"],
    [for key, value in local.worker_environment : "export ${key}='${value}'"],
    [file("${local.scripts_dir}/k3s-agent.sh")]
  )))

  iam_instance_profile {
    name = aws_iam_instance_profile.nodes["worker"].name
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  monitoring {
    enabled = true
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_type           = "gp3"
      volume_size           = 12
      encrypted             = true
      delete_on_termination = true
    }
  }

  credit_specification {
    cpu_credits = "standard"
  }
}

resource "aws_autoscaling_group" "worker" {
  name                    = "${var.prefix}-k3s-workers"
  min_size                = 2
  max_size                = 4
  desired_capacity        = 2
  vpc_zone_identifier     = var.subnet_ids
  target_group_arns       = [var.target_group_arn]
  default_instance_warmup = local.node_warmup

  launch_template {
    id      = aws_launch_template.worker.id
    version = aws_launch_template.worker.latest_version
  }

  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 50
    }
  }

  tag {
    key                 = "Name"
    value               = "${var.prefix}-k3s-worker"
    propagate_at_launch = true
  }

  tag {
    key                 = "Project"
    value               = var.prefix
    propagate_at_launch = true
  }

  tag {
    key                 = "Cluster"
    value               = var.cluster
    propagate_at_launch = true
  }

  lifecycle {
    ignore_changes = [desired_capacity]
  }
}

resource "aws_autoscaling_policy" "worker_cpu" {
  name                   = "${var.prefix}-${var.traffic_pattern}-cpu"
  autoscaling_group_name = aws_autoscaling_group.worker.name
  policy_type            = "TargetTrackingScaling"

  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }
    target_value = var.scale_cpu_pct
  }
}

output "server_instance_id" {
  value = aws_instance.server.id
}

output "worker_asg" {
  value = aws_autoscaling_group.worker.name
}
