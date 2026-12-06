locals {
  snapshot_arn = "arn:${local.partition}:ec2:${var.region}::snapshot/*"
  snapshot_tags = {
    "aws:ResourceTag/Project"       = var.prefix
    "aws:ResourceTag/SnapshotGroup" = "${var.prefix}-postgresql"
  }
}

resource "aws_iam_role" "snapshot" {
  name = "${var.prefix}-snapshot-role"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Action = "sts:AssumeRole", Principal = { Service = "dlm.amazonaws.com" } }]
  })
}

resource "aws_iam_role_policy" "snapshot" {
  name = "${var.prefix}-snapshot"
  role = aws_iam_role.snapshot.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Action    = "ec2:CreateSnapshot"
        Resource  = "arn:${local.partition}:ec2:${var.region}:${local.account_id}:volume/*"
        Condition = { StringEquals = local.snapshot_tags }
      },
      {
        Effect   = "Allow"
        Action   = ["ec2:CreateSnapshot", "ec2:CreateTags"]
        Resource = local.snapshot_arn
      },
      {
        Effect    = "Allow"
        Action    = "ec2:DeleteSnapshot"
        Resource  = local.snapshot_arn
        Condition = { StringEquals = local.snapshot_tags }
      },
      {
        Effect   = "Allow"
        Action   = ["ec2:DescribeInstances", "ec2:DescribeVolumes", "ec2:DescribeSnapshots"]
        Resource = "*"
      },
      {
        Effect = "Allow"
        Action = [
          "events:PutRule", "events:DeleteRule", "events:DescribeRule", "events:EnableRule",
          "events:DisableRule", "events:ListTargetsByRule", "events:PutTargets", "events:RemoveTargets"
        ]
        Resource = "arn:${local.partition}:events:${var.region}:${local.account_id}:rule/AwsDataLifecycleRule.managed-cwe.*"
      }
    ]
  })
}
