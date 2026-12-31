output "instance_id" {
  description = "EC2 instance ID. Set this as the EC2_INSTANCE_ID GitHub Actions variable."
  value       = aws_instance.app.id
}

output "instance_public_ip" {
  description = "Public IP of the EC2 instance."
  value       = aws_instance.app.public_ip
}

output "instance_public_dns" {
  description = "Public DNS name of the EC2 instance."
  value       = aws_instance.app.public_dns
}

output "app_url" {
  description = "Base URL of the deployed service."
  value       = "http://${aws_instance.app.public_dns}:${var.app_port}"
}

output "github_deploy_role_arn" {
  description = "IAM role GitHub Actions assumes through OIDC. Set this as the AWS_ROLE_ARN GitHub Actions variable."
  value       = aws_iam_role.github_deploy.arn
}

output "cloudwatch_log_group" {
  description = "CloudWatch log group receiving container logs."
  value       = aws_cloudwatch_log_group.app.name
}
