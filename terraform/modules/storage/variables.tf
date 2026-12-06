variable "prefix" {
  type = string
}

variable "bucket_name" {
  type = string
}

variable "backup_retention_days" {
  type = number
}

variable "backup_interval_hours" {
  type = number
}

variable "snapshot_role_arn" {
  type = string
}
