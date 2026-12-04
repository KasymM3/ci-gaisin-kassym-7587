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

resource "aws_lb" "app" {
  name                       = "${var.prefix}-alb"
  load_balancer_type         = "application"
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
    path = "/readyz"
  }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.app.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}

output "url" {
  value = "http://${aws_lb.app.dns_name}"
}

output "target_group_arn" {
  value      = aws_lb_target_group.app.arn
  depends_on = [aws_lb_listener.http]
}

output "lb_arn_suffix" {
  value = aws_lb.app.arn_suffix
}

output "target_arn_suffix" {
  value = aws_lb_target_group.app.arn_suffix
}
