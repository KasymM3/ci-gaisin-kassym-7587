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

variable "server_security_group_id" {
  type = string
}

variable "subnet_ids" {
  type = list(string)
}

variable "server_ip" {
  type = string
}

variable "join_token_name" {
  type = string
}

variable "server_profile_name" {
  type = string
}

variable "agent_profile_name" {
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

locals {
  scripts_dir = "${path.module}/../../../scripts"
  k3s_version = "v1.34.11+k3s1"
  node_warmup = var.traffic_pattern == "steady" ? 180 : 90
  server_environment = {
    AWS_DEFAULT_REGION = var.region
    TOKEN_PARAMETER    = aws_ssm_parameter.agent_token.name
    SERVER_IP          = var.server_ip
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

resource "random_password" "agent_token" {
  length  = 64
  special = false
}

resource "aws_ssm_parameter" "agent_token" {
  name  = var.join_token_name
  type  = "SecureString"
  tier  = "Standard"
  value = "node-${random_password.agent_token.result}"

  # The server adds its CA hash to the same credential after starting k3s.
  lifecycle {
    ignore_changes = [value]
  }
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
    name = var.server_profile_name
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
  vpc_security_group_ids      = [var.security_group_id, var.server_security_group_id]
  associate_public_ip_address = false

  launch_template {
    id      = aws_launch_template.server.id
    version = aws_launch_template.server.latest_version
  }

  tags = { Name = "${var.prefix}-k3s-server", Cluster = var.cluster, Role = "k3s-server" }

  lifecycle {
    # Bootstrap data is managed by the launch template.
    ignore_changes       = [user_data]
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
    name = var.agent_profile_name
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
