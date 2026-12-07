data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  partition  = data.aws_partition.current.partition
  account_id = data.aws_caller_identity.current.account_id
  ec2_roles  = toset(["k3s-agent", "k3s-server", "db"])

  parameter_arn_prefix = "arn:${local.partition}:ssm:${var.region}:${local.account_id}:parameter"
  join_token_arn       = "${local.parameter_arn_prefix}${var.join_token_name}"
  database_parameter_arns = {
    for key, name in var.database_parameter_names : key => "${local.parameter_arn_prefix}${name}"
  }
  primary_secret_arns = [for key in ["admin", "app_rw", "app_ro"] : local.database_parameter_arns[key]]
  allowed_parameter_arns = {
    k3s-agent = [local.join_token_arn]
    k3s-server = [
      local.join_token_arn,
      local.database_parameter_arns.app_rw,
      local.database_parameter_arns["app-key"],
    ]
    db = concat(local.primary_secret_arns, [local.database_parameter_arns.replication])
  }
  parameter_read_actions = ["ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath", "ssm:GetParameterHistory"]

  ecr_pull_statements = [
    {
      Effect   = "Allow"
      Action   = "ecr:GetAuthorizationToken"
      Resource = "*"
    },
    {
      Effect   = "Allow"
      Action   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
      Resource = var.image_repository_arn
    }
  ]

  s3_statements = {
    for prefix in ["attachments", "backups"] : prefix => [
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:AbortMultipartUpload"]
        Resource = "${var.bucket_arn}/${prefix}/*"
      },
      {
        Effect   = "Allow"
        Action   = "s3:ListBucket"
        Resource = var.bucket_arn
        Condition = {
          StringLike = { "s3:prefix" = "${prefix}/*" }
        }
      }
    ]
  }
  db_log_group = "arn:${local.partition}:logs:${var.region}:${local.account_id}:log-group:/${var.prefix}/postgresql"

  app_log_group      = "arn:${local.partition}:logs:${var.region}:${local.account_id}:log-group:/${var.prefix}/app"
  log_stream_actions = ["logs:CreateLogStream", "logs:PutLogEvents"]

  # Keep primary credentials restricted to the primary EC2 even though both DBs use one profile.
  db_primary_restrictions = [
    for key, value in {
      "aws:Ec2InstanceSourceVpc"         = var.vpc_id
      "aws:Ec2InstanceSourcePrivateIPv4" = var.database_primary_ip
      } : {
      Effect    = "Deny"
      Action    = local.parameter_read_actions
      Resource  = local.primary_secret_arns
      Condition = { StringNotEquals = { (key) = value } }
    }
  ]

  ec2_workload_statements = {
    k3s-agent = concat(local.ecr_pull_statements, local.s3_statements.attachments, [
      {
        Effect   = "Allow"
        Action   = local.log_stream_actions
        Resource = "${local.app_log_group}:log-stream:*"
      },
      {
        Effect   = "Allow"
        Action   = "logs:DescribeLogStreams"
        Resource = local.app_log_group
      }
    ])
    k3s-server = concat(local.ecr_pull_statements, local.s3_statements.attachments, [
      { Effect = "Allow", Action = "ssm:PutParameter", Resource = local.join_token_arn }
    ])
    db = concat(local.s3_statements.backups, local.db_primary_restrictions, [
      {
        Effect    = "Allow"
        Action    = "cloudwatch:PutMetricData"
        Resource  = "*"
        Condition = { StringEquals = { "cloudwatch:namespace" = "${var.prefix}/Database" } }
      },
      {
        Effect   = "Allow"
        Action   = ["logs:DescribeLogStreams"]
        Resource = local.db_log_group
      },
      {
        Effect   = "Allow"
        Action   = local.log_stream_actions
        Resource = "${local.db_log_group}:log-stream:*"
      }
    ])
  }
}

resource "aws_iam_role" "ec2" {
  for_each = local.ec2_roles

  name = "${var.prefix}-${each.key}-role"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Action = "sts:AssumeRole", Principal = { Service = "ec2.amazonaws.com" } }]
  })
}

resource "aws_iam_role_policy_attachment" "ssm" {
  for_each = local.ec2_roles

  role       = aws_iam_role.ec2[each.key].name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "ec2" {
  for_each = local.ec2_roles

  name = "${var.prefix}-${each.key}"
  role = aws_iam_role.ec2[each.key].name
  policy = jsonencode({
    Version = "2012-10-17"
    # The SSM managed policy grants GetParameter and GetParameters on all resources.
    Statement = concat([
      {
        Effect      = "Deny"
        Action      = local.parameter_read_actions
        NotResource = local.allowed_parameter_arns[each.key]
      }
    ], local.ec2_workload_statements[each.key])
  })
}

resource "aws_iam_instance_profile" "ec2" {
  for_each = local.ec2_roles

  name = "${var.prefix}-${each.key}-profile"
  role = aws_iam_role.ec2[each.key].name

  depends_on = [aws_iam_role_policy_attachment.ssm, aws_iam_role_policy.ec2]
}
