variable "region" {
  type = string
}

variable "theme" {
  type = string
}

variable "resource_prefix" {
  type = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,20}[a-z0-9]$", var.resource_prefix))
    error_message = "Use 3 to 22 lowercase letters, digits or hyphens, starting with a letter."
  }
}

variable "vpc_cidr" {
  type = string

  validation {
    condition     = can(cidrnetmask(var.vpc_cidr)) && endswith(var.vpc_cidr, "/16") && !contains(["10.42.0.0", "10.43.0.0"], try(cidrhost(var.vpc_cidr, 0), ""))
    error_message = "Provide an IPv4 /16 CIDR outside the Kubernetes pod and service ranges."
  }
}

variable "traffic_pattern" {
  type = string

  validation {
    condition     = contains(["steady", "spiky"], var.traffic_pattern)
    error_message = "The worker scaling policy supports steady and spiky traffic."
  }
}

variable "rpo_hours" {
  type = number

  validation {
    condition     = contains([1, 2, 3, 4, 6, 8, 12, 24], var.rpo_hours)
    error_message = "Use a snapshot interval supported by EBS Data Lifecycle Manager."
  }
}

variable "rto_hours" {
  type = number

  validation {
    condition     = var.rto_hours > 0
    error_message = "The recovery time objective must be positive."
  }
}

variable "monthly_budget_usd" {
  type = number

  validation {
    condition     = var.monthly_budget_usd > 0
    error_message = "The monthly budget must be positive."
  }
}

variable "db_engine" {
  type = string

  validation {
    condition     = var.db_engine == "postgresql"
    error_message = "The database module implements self-hosted PostgreSQL."
  }
}

variable "clickhouse_required" {
  type = bool

  validation {
    condition     = !var.clickhouse_required
    error_message = "This variant uses PostgreSQL without a ClickHouse node."
  }
}

variable "cluster" {
  type = string

  validation {
    condition     = var.cluster == "k3s-on-autoscaled-vms"
    error_message = "The cluster module implements k3s with an EC2 worker Auto Scaling group."
  }
}

variable "hpa_cpu_target" {
  type = number

  validation {
    condition     = var.hpa_cpu_target == floor(var.hpa_cpu_target) && var.hpa_cpu_target >= 1 && var.hpa_cpu_target <= 100
    error_message = "The HPA CPU target must be an integer between 1 and 100."
  }
}

variable "password_min_length" {
  type = number

  validation {
    condition     = var.password_min_length == floor(var.password_min_length) && var.password_min_length >= 16 && var.password_min_length <= 64
    error_message = "The password minimum length must be an integer between 16 and 64."
  }
}

variable "password_require_symbol" {
  type = bool
}

variable "alert_cpu_pct" {
  type = number

  validation {
    condition     = var.alert_cpu_pct > 0 && var.alert_cpu_pct <= 100
    error_message = "The CPU alarm threshold must be greater than zero and at most 100."
  }
}

variable "alert_5xx_per_min" {
  type = number

  validation {
    condition     = var.alert_5xx_per_min >= 1
    error_message = "The HTTP 5xx alarm threshold must be at least one response per minute."
  }
}

variable "backup_retention_days" {
  type = number

  validation {
    condition     = var.backup_retention_days == floor(var.backup_retention_days) && var.backup_retention_days >= 1
    error_message = "Backup retention must be a positive whole number of days."
  }
}

variable "storage_bucket_name" {
  description = "Override the default project storage bucket name if it is already taken."
  type        = string
  default     = null
}

variable "github_oidc_subject_prefix" {
  description = "Repository subject prefix reported by the GitHub Actions OIDC customization API."
  type        = string
}

variable "github_branch" {
  description = "GitHub branch allowed to assume the deploy role."
  type        = string
  default     = "main"
}

variable "github_oidc_provider_arn" {
  description = "ARN of an existing account-wide GitHub OIDC provider. Leave unset to create one."
  type        = string
  default     = null
}

variable "notification_email" {
  sensitive   = true
  description = "Optional address for the SNS subscription to budget and CloudWatch alerts. Supply through TF_VAR_notification_email."
  type        = string
  default     = null

  validation {
    condition     = var.notification_email == null ? true : can(regex("^[^@ ]+@[^@ ]+$", var.notification_email))
    error_message = "Enter a valid email address."
  }
}
