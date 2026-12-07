variable "prefix" {
  type = string
}

variable "worker_asg" {
  type = string
}

variable "lb_arn_suffix" {
  type = string
}

variable "target_arn_suffix" {
  type = string
}

variable "alert_cpu_pct" {
  type = number
}

variable "alert_5xx_per_min" {
  type = number
}

variable "monthly_budget_usd" {
  type = number
}

variable "notification_email" {
  type      = string
  sensitive = true
  default   = null
}

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

resource "aws_budgets_budget" "monthly" {
  name         = "${var.prefix}-budget"
  budget_type  = "COST"
  time_unit    = "MONTHLY"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"

  dynamic "notification" {
    for_each = [50, 80, 100]

    content {
      comparison_operator        = "GREATER_THAN"
      notification_type          = "ACTUAL"
      threshold                  = notification.value
      threshold_type             = "PERCENTAGE"
      subscriber_email_addresses = var.notification_email == null ? [] : [var.notification_email]
      subscriber_sns_topic_arns  = var.notification_email == null ? [aws_sns_topic.alerts.arn] : []
    }
  }

  depends_on = [aws_sns_topic_policy.alerts]
}

resource "aws_sns_topic" "alerts" {
  name = "${var.prefix}-alerts"
}

resource "aws_sns_topic_policy" "alerts" {
  arn = aws_sns_topic.alerts.arn
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([
      {
        Sid       = "Owner"
        Effect    = "Allow"
        Principal = { AWS = "*" }
        Action = [
          "SNS:GetTopicAttributes", "SNS:SetTopicAttributes", "SNS:AddPermission", "SNS:RemovePermission",
          "SNS:DeleteTopic", "SNS:Subscribe", "SNS:ListSubscriptionsByTopic", "SNS:Publish"
        ]
        Resource  = aws_sns_topic.alerts.arn
        Condition = { StringEquals = { "AWS:SourceOwner" = data.aws_caller_identity.current.account_id } }
      }
      ], [
      for id, permission in {
        CloudWatchPublish = {
          service = "cloudwatch.amazonaws.com"
          source  = "arn:${data.aws_partition.current.partition}:cloudwatch:${var.region}:${data.aws_caller_identity.current.account_id}:alarm:${var.prefix}-*"
        }
        BudgetsPublish = {
          service = "budgets.amazonaws.com"
          source  = "arn:${data.aws_partition.current.partition}:budgets::${data.aws_caller_identity.current.account_id}:*"
        }
        } : {
        Sid       = id
        Effect    = "Allow"
        Principal = { Service = permission.service }
        Action    = "SNS:Publish"
        Resource  = aws_sns_topic.alerts.arn
        Condition = {
          StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
          ArnLike      = { "aws:SourceArn" = permission.source }
        }
      }
    ])
  })
}

resource "aws_sns_topic_subscription" "email" {
  count = var.notification_email == null ? 0 : 1

  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.notification_email
}

resource "aws_cloudwatch_metric_alarm" "cpu" {
  alarm_name          = "${var.prefix}-worker-cpu"
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  statistic           = "Average"
  period              = 60
  evaluation_periods  = 3
  threshold           = var.alert_cpu_pct
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
  dimensions          = { AutoScalingGroupName = var.worker_asg }
}

locals {
  alb_alarms = {
    "unhealthy-targets" = {
      metric    = "UnHealthyHostCount"
      statistic = "Maximum"
      threshold = 1
      periods   = 2
    }
    "target-latency" = {
      metric    = "TargetResponseTime"
      statistic = null
      threshold = 1
      periods   = 3
    }
  }
}

resource "aws_cloudwatch_metric_alarm" "alb" {
  for_each = local.alb_alarms

  alarm_name          = "${var.prefix}-${each.key}"
  namespace           = "AWS/ApplicationELB"
  metric_name         = each.value.metric
  statistic           = each.value.statistic
  extended_statistic  = each.key == "target-latency" ? "p95" : null
  period              = 60
  evaluation_periods  = each.value.periods
  threshold           = each.value.threshold
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  dimensions = {
    LoadBalancer = var.lb_arn_suffix
    TargetGroup  = var.target_arn_suffix
  }
}
