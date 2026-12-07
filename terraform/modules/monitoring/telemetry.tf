variable "region" {
  type = string
}

variable "database_instance_ids" {
  type = map(string)
}

locals {
  database_namespace = "${var.prefix}/Database"
  alb_namespace      = "AWS/ApplicationELB"
  db_disk_dimensions = {
    path   = "/var/lib/pgsql/campus-data"
    fstype = "xfs"
  }
  alb_5xx = {
    alb_5xx    = { metric = "HTTPCode_ELB_5XX_Count", dimensions = { LoadBalancer = var.lb_arn_suffix } }
    target_5xx = { metric = "HTTPCode_Target_5XX_Count", dimensions = { LoadBalancer = var.lb_arn_suffix, TargetGroup = var.target_arn_suffix } }
  }
  panels = [
    { title = "ALB requests per second", metrics = [
      ["AWS/ApplicationELB", "RequestCount", "LoadBalancer", var.lb_arn_suffix, { id = "requests", stat = "Sum", visible = false }],
      [{ expression = "requests/PERIOD(requests)", label = "Requests/s", id = "rate" }],
    ] },
    { title = "ALB and target 5xx per minute", metrics = [
      for source, series in local.alb_5xx :
      concat([local.alb_namespace, series.metric], flatten([for name, value in series.dimensions : [name, value]]), [{ label = source, stat = "Sum" }])
    ] },
    { title = "ALB response time p95 (seconds)", metrics = [
      [local.alb_namespace, "TargetResponseTime", "LoadBalancer", var.lb_arn_suffix, "TargetGroup", var.target_arn_suffix, { stat = "p95" }],
    ] },
    { title = "EC2 workers: CPU (%)", metrics = [
      ["AWS/EC2", "CPUUtilization", "AutoScalingGroupName", var.worker_asg, { stat = "Average" }],
    ] },
    { title = "PostgreSQL RAM used (%)", metrics = [
      for role, instance in var.database_instance_ids :
      [local.database_namespace, "mem_used_percent", "InstanceId", instance, { label = role }]
    ] },
    { title = "PostgreSQL data disk used (%)", metrics = [
      for role, instance in var.database_instance_ids :
      [local.database_namespace, "disk_used_percent", "InstanceId", instance, "path", local.db_disk_dimensions.path, "fstype", local.db_disk_dimensions.fstype, { label = role }]
    ] },
    { title = "PostgreSQL streaming replay lag (seconds)", metrics = [
      [local.database_namespace, "ReplicationLagSeconds", "InstanceId", var.database_instance_ids["replica"]],
    ] },
    { title = "PostgreSQL client connections", metrics = [
      for role, instance in var.database_instance_ids :
      [local.database_namespace, "DatabaseConnections", "InstanceId", instance, { label = role }]
    ] },
  ]
}

resource "aws_cloudwatch_log_group" "workload" {
  for_each          = toset(["app", "postgresql"])
  name              = "/${var.prefix}/${each.key}"
  retention_in_days = 7
}

resource "aws_cloudwatch_query_definition" "request_tracking" {
  name            = "${var.prefix}/Request ID"
  log_group_names = [aws_cloudwatch_log_group.workload["app"].name]
  query_string    = <<-QUERY
    fields @timestamp, request_id, method, path, status, duration_ms
    | filter ispresent(request_id)
    | sort @timestamp desc
    | limit 20
  QUERY
}

resource "aws_cloudwatch_dashboard" "project" {
  dashboard_name = "${var.prefix}-dashboard"
  dashboard_body = jsonencode({
    start = "-PT3H"
    widgets = [for index, panel in local.panels : {
      type   = "metric"
      x      = (index % 2) * 12
      y      = floor(index / 2) * 6
      width  = 12
      height = 6
      properties = {
        view    = "timeSeries"
        region  = var.region
        title   = panel.title
        period  = 60
        metrics = panel.metrics
      }
    }]
  })
}

resource "aws_cloudwatch_metric_alarm" "http_5xx" {
  alarm_name          = "${var.prefix}-http-5xx"
  alarm_description   = "More than the configured combined load balancer and target 5xx responses in one minute."
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  threshold           = var.alert_5xx_per_min
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]

  metric_query {
    id          = "total"
    expression  = "SUM(METRICS())"
    label       = "Total 5xx per minute"
    return_data = true
  }

  dynamic "metric_query" {
    for_each = local.alb_5xx
    content {
      id = metric_query.key
      metric {
        namespace   = local.alb_namespace
        metric_name = metric_query.value.metric
        dimensions  = metric_query.value.dimensions
        stat        = "Sum"
        period      = 60
      }
    }
  }
}

moved {
  from = aws_cloudwatch_metric_alarm.alb["http-5xx"]
  to   = aws_cloudwatch_metric_alarm.http_5xx
}

resource "aws_cloudwatch_metric_alarm" "db_disk" {
  for_each            = var.database_instance_ids
  alarm_name          = "${var.prefix}-${each.key}-db-disk"
  namespace           = local.database_namespace
  metric_name         = "disk_used_percent"
  period              = 60
  statistic           = "Average"
  evaluation_periods  = 2
  threshold           = 80
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"
  dimensions          = merge(local.db_disk_dimensions, { InstanceId = each.value })
  alarm_actions       = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "replication" {
  alarm_name          = "${var.prefix}-replication-lag"
  alarm_description   = "Replica replay lag above one minute or streaming replica telemetry unavailable."
  namespace           = local.database_namespace
  metric_name         = "ReplicationLagSeconds"
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  threshold           = 60
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "breaching"
  dimensions          = { InstanceId = var.database_instance_ids["replica"] }
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

resource "aws_ssm_document" "db_telemetry" {
  name          = "${var.prefix}-db-monitoring"
  document_type = "Command"
  content = jsonencode({
    schemaVersion = "2.2"
    description   = "Configure CloudWatch logging and Prometheus metrics for PostgreSQL hosts."
    mainSteps = [{
      action = "aws:runShellScript"
      name   = "configureDatabaseTelemetry"
      inputs = {
        timeoutSeconds = "600"
        runCommand = [
          "export RESOURCE_PREFIX='${var.prefix}' AWS_DEFAULT_REGION='${var.region}'",
          "printf '%s' '${base64gzip(file("${path.module}/../../../scripts/configure-db-telemetry.sh"))}' | base64 -d | gzip -d | bash"
        ]
      }
    }]
  })
}

resource "aws_ssm_association" "db_telemetry" {
  name             = aws_ssm_document.db_telemetry.name
  association_name = "${var.prefix}-db-monitoring"
  document_version = aws_ssm_document.db_telemetry.latest_version

  targets {
    key    = "InstanceIds"
    values = values(var.database_instance_ids)
  }

  depends_on = [aws_cloudwatch_log_group.workload]
}
