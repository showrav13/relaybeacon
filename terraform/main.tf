# The default VPC is used on purpose: this is a single small instance,
# and a custom VPC would add cost and complexity without changing the
# security posture (no SSH ingress, SSM for administration).
data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

data "aws_ami" "amazon_linux_2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-*-x86_64"]
  }

  filter {
    name   = "architecture"
    values = ["x86_64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

resource "aws_security_group" "app" {
  name        = "${var.project_name}-${var.environment}-app"
  description = "RelayBeacon app port only. No SSH: administration and deploys go through SSM."
  vpc_id      = data.aws_vpc.default.id

  ingress {
    description = "RelayBeacon HTTP"
    from_port   = var.app_port
    to_port     = var.app_port
    protocol    = "tcp"
    cidr_blocks = var.allowed_app_cidr_blocks
  }

  # Outbound access is needed to pull the image from GHCR and to reach
  # SSM and CloudWatch Logs endpoints.
  egress {
    description = "Outbound to GHCR, SSM and CloudWatch Logs"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project_name}-${var.environment}-app"
  }
}

resource "aws_cloudwatch_log_group" "app" {
  name              = "/${var.project_name}/${var.environment}/app"
  retention_in_days = var.log_retention_days

  tags = {
    Name = "${var.project_name}-${var.environment}-app"
  }
}

resource "aws_instance" "app" {
  ami                         = data.aws_ami.amazon_linux_2023.id
  instance_type               = var.instance_type
  subnet_id                   = sort(data.aws_subnets.default.ids)[0]
  vpc_security_group_ids      = [aws_security_group.app.id]
  iam_instance_profile        = aws_iam_instance_profile.app.name
  associate_public_ip_address = true

  # No key pair: there is deliberately no SSH access to this instance.
  user_data = templatefile("${path.module}/user_data.sh.tftpl", {
    app_port         = var.app_port
    aws_region       = var.aws_region
    downstream_url   = var.downstream_url
    environment      = var.environment
    image_repository = var.image_repository
    initial_image_tag = var.initial_image_tag
    log_group_name   = aws_cloudwatch_log_group.app.name
    webhook_secret   = var.webhook_secret
  })
  user_data_replace_on_change = true

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = var.root_volume_size_gb
    encrypted   = true
  }

  tags = {
    Name = "${var.project_name}-${var.environment}"
  }
}
