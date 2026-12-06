locals {
  bucket_name = coalesce(var.bucket_name, "${var.prefix}-storage")
}

resource "aws_s3_bucket" "data" {
  bucket        = local.bucket_name
  force_destroy = false
  tags          = { Name = local.bucket_name }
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

resource "aws_s3_bucket_ownership_controls" "data" {
  bucket = aws_s3_bucket.data.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "data" {
  bucket = aws_s3_bucket.data.id

  rule {
    id     = "attachments-storage-transition"
    status = "Enabled"

    filter {
      and {
        prefix                   = "attachments/"
        object_size_greater_than = 131071
      }
    }

    transition {
      days          = 30
      storage_class = "INTELLIGENT_TIERING"
    }
  }

  rule {
    id     = "cleanup-old-attachment-versions"
    status = "Enabled"

    filter {
      prefix = "attachments/"
    }

    noncurrent_version_expiration {
      noncurrent_days = 30
    }
  }

  rule {
    id     = "backup-retention"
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

  rule {
    id     = "cleanup-backup-delete-markers"
    status = "Enabled"

    filter {
      prefix = "backups/"
    }

    expiration {
      expired_object_delete_marker = true
    }
  }

  depends_on = [aws_s3_bucket_versioning.data]
}

resource "aws_dlm_lifecycle_policy" "database" {
  description        = "${var.prefix} PostgreSQL volume snapshots"
  execution_role_arn = var.snapshot_role_arn
  state              = "ENABLED"

  policy_details {
    resource_types = ["VOLUME"]
    target_tags    = { SnapshotGroup = "${var.prefix}-postgresql" }

    schedule {
      name      = "postgresql"
      copy_tags = true

      create_rule {
        # Start after the S3 backup window to spread disk I/O.
        cron_expression = "cron(15 0/${var.backup_interval_hours} * * ? *)"
      }

      retain_rule {
        interval      = var.backup_retention_days
        interval_unit = "DAYS"
      }
    }
  }
}

resource "aws_ecr_repository" "app" {
  name                 = "${var.prefix}-app"
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }
}

resource "aws_ecr_lifecycle_policy" "app" {
  repository = aws_ecr_repository.app.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Retain 10 images for rollback"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 10
      }
      action = { type = "expire" }
    }]
  })
}
