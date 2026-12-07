variable "prefix" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "public_subnets" {
  type = list(string)
}

variable "security_group_id" {
  type = string
}

variable "ingress_node_port" {
  type = number
}

terraform {
  required_providers {
    time = {
      source  = "hashicorp/time"
      version = "~> 0.13"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }
}

resource "aws_lb" "app" {
  name                       = "${var.prefix}-alb"
  load_balancer_type         = "application"
  internal                   = false
  subnets                    = var.public_subnets
  security_groups            = [var.security_group_id]
  drop_invalid_header_fields = true
}

resource "aws_lb_target_group" "app" {
  name                 = "${var.prefix}-app"
  vpc_id               = var.vpc_id
  port                 = var.ingress_node_port
  protocol             = "HTTP"
  target_type          = "instance"
  deregistration_delay = 30

  health_check {
    path                = "/readyz"
    matcher             = "200"
    interval            = 10
    timeout             = 5
    healthy_threshold   = 3
    unhealthy_threshold = 2
  }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.app.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type = "redirect"

    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
}

resource "tls_private_key" "app" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_self_signed_cert" "app" {
  private_key_pem       = tls_private_key.app.private_key_pem
  dns_names             = [aws_lb.app.dns_name]
  validity_period_hours = 90 * 24
  early_renewal_hours   = 7 * 24
  allowed_uses          = ["digital_signature", "key_encipherment", "server_auth"]

  subject {
    common_name = aws_lb.app.dns_name
  }
}

# ACM checks NotBefore against AWS time, which may lag the Terraform host.
resource "time_sleep" "certificate_valid" {
  create_duration = "20s"
  triggers = {
    certificate_id = tls_self_signed_cert.app.id
  }
}

resource "aws_acm_certificate" "app" {
  depends_on       = [time_sleep.certificate_valid]
  private_key      = tls_private_key.app.private_key_pem
  certificate_body = tls_self_signed_cert.app.cert_pem
}

resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.app.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = aws_acm_certificate.app.arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}

output "url" {
  value = "https://${aws_lb.app.dns_name}"
}

output "target_group_arn" {
  value      = aws_lb_target_group.app.arn
  depends_on = [aws_lb_listener.https]
}

output "lb_arn_suffix" {
  value = aws_lb.app.arn_suffix
}

output "target_arn_suffix" {
  value = aws_lb_target_group.app.arn_suffix
}

output "certificate_pem" {
  value = tls_self_signed_cert.app.cert_pem
}
