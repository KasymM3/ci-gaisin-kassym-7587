variable "kubernetes_server_instance_id" {
  type = string
}

variable "database_hosts" {
  type = map(string)
}

locals {
  kubernetes_monitoring_dir = "${path.module}/../../../deploy/monitoring"
  kubernetes_monitoring_files = {
    for name in fileset(local.kubernetes_monitoring_dir, "*") :
    name => base64gzip(file("${local.kubernetes_monitoring_dir}/${name}"))
  }
}

resource "aws_ssm_document" "kubernetes_telemetry" {
  name          = "${var.prefix}-kubernetes-monitoring"
  document_type = "Command"
  content = jsonencode({
    schemaVersion = "2.2"
    description   = "Deploy Prometheus, Grafana, kube-state-metrics and Fluent Bit to the private k3s cluster."
    mainSteps = [{
      action = "aws:runShellScript"
      name   = "configureKubernetesTelemetry"
      inputs = {
        timeoutSeconds = "900"
        runCommand = concat([
          "set -eu",
          "umask 077",
          "bundle=$(mktemp -d)",
          "trap 'rm -rf -- \"$bundle\"' EXIT",
          "cd \"$bundle\"",
          "export KUBECONFIG=/etc/rancher/k3s/k3s.yaml",
          "export RESOURCE_PREFIX='${var.prefix}' AWS_DEFAULT_REGION='${var.region}' DB_PRIMARY='${var.database_hosts["primary"]}' DB_REPLICA='${var.database_hosts["replica"]}'"
          ], [
          for name, contents in local.kubernetes_monitoring_files :
          "printf '%s' '${contents}' | base64 -d | gzip -d > '${name}'"
        ], ["bash apply.sh"])
      }
    }]
  })
}

resource "aws_ssm_association" "kubernetes_telemetry" {
  name             = aws_ssm_document.kubernetes_telemetry.name
  association_name = "${var.prefix}-kubernetes-monitoring"
  document_version = aws_ssm_document.kubernetes_telemetry.latest_version

  targets {
    key    = "InstanceIds"
    values = [var.kubernetes_server_instance_id]
  }

  depends_on = [aws_cloudwatch_log_group.workload]
}
