output "k3s_agent_profile_name" {
  value = aws_iam_instance_profile.ec2["k3s-agent"].name
}

output "k3s_server_profile_name" {
  value = aws_iam_instance_profile.ec2["k3s-server"].name
}

output "db_profile_name" {
  value = aws_iam_instance_profile.ec2["db"].name
}

output "github_deploy_role_arn" {
  value = aws_iam_role.github_deploy.arn
}

output "snapshot_role_arn" {
  value      = aws_iam_role.snapshot.arn
  depends_on = [aws_iam_role_policy.snapshot]
}
