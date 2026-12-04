variable "prefix" {
  type = string
}

variable "backup_retention_days" {
  type = number
}

variable "rpo_hours" {
  type = number
}

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

resource "aws_s3_bucket" "data" {
  bucket = "${var.prefix}-${data.aws_caller_identity.current.account_id}"
  tags   = { Name = "${var.prefix}-data" }
}

resource "aws_s3_bucket_public_access_block" "data" {
  bucket                  = aws_s3_bucket.data.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "data" {
  bucket = aws_s3_bucket.data.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_versioning" "data" {
  bucket = aws_s3_bucket.data.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "data" {
  bucket = aws_s3_bucket.data.id

  rule {
    id     = "attachment-versions"
    status = "Enabled"

    filter {
      prefix = "items/"
    }

    transition {
      days          = 30
      storage_class = "STANDARD_IA"
    }

    noncurrent_version_expiration {
      noncurrent_days = var.backup_retention_days
    }
  }

  rule {
    id     = "logical-backups"
    status = "Enabled"

    filter {
      prefix = "backups/"
    }

    expiration {
      days = var.backup_retention_days
    }

    noncurrent_version_expiration {
      noncurrent_days = 1
    }
  }

  depends_on = [aws_s3_bucket_versioning.data]
}

resource "aws_iam_role" "snapshots" {
  name = "${var.prefix}-dlm"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Action = "sts:AssumeRole", Principal = { Service = "dlm.amazonaws.com" } }]
  })
}

resource "aws_iam_role_policy_attachment" "snapshots" {
  role       = aws_iam_role.snapshots.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole"
}

resource "aws_dlm_lifecycle_policy" "database" {
  description        = "${var.prefix} PostgreSQL volume snapshots"
  execution_role_arn = aws_iam_role.snapshots.arn
  state              = "ENABLED"

  policy_details {
    resource_types = ["VOLUME"]
    target_tags    = { SnapshotGroup = "${var.prefix}-postgresql" }

    schedule {
      name      = "postgresql"
      copy_tags = true

      create_rule {
        interval      = var.rpo_hours
        interval_unit = "HOURS"
        times         = ["00:00"]
      }

      retain_rule {
        interval      = var.backup_retention_days
        interval_unit = "DAYS"
      }
    }
  }

  depends_on = [aws_iam_role_policy_attachment.snapshots]
}

resource "aws_ecr_repository" "app" {
  name = var.prefix

  image_scanning_configuration {
    scan_on_push = true
  }
}

output "bucket_name" {
  value = aws_s3_bucket.data.id
}

output "bucket_arn" {
  value = aws_s3_bucket.data.arn
}

output "image_repository_arn" {
  value = aws_ecr_repository.app.arn
}

output "image_repository_url" {
  value = aws_ecr_repository.app.repository_url
}
