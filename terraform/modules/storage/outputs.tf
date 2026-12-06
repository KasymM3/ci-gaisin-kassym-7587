output "bucket_name" {
  value = aws_s3_bucket.data.bucket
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
