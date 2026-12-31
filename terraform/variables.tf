variable "aws_region" {
  description = "AWS region to deploy into."
  type        = string
  default     = "ap-southeast-1"
}

variable "environment" {
  description = "Deployment environment name, used in resource names and tags."
  type        = string
  default     = "staging"

  validation {
    condition     = contains(["staging", "production"], var.environment)
    error_message = "environment must be staging or production."
  }
}

variable "project_name" {
  description = "Project name used in resource names and tags."
  type        = string
  default     = "relaybeacon"
}

variable "instance_type" {
  description = "EC2 instance type (x86_64). t3.micro is Free Tier eligible in many regions; check your account and region before applying."
  type        = string
  default     = "t3.micro"
}

variable "root_volume_size_gb" {
  description = "Size of the encrypted gp3 root volume in GiB."
  type        = number
  default     = 30
}

variable "app_port" {
  description = "Public port the RelayBeacon container is exposed on."
  type        = number
  default     = 8080
}

variable "allowed_app_cidr_blocks" {
  description = "CIDR blocks allowed to reach the app port. Restrict this to your own IP (for example 203.0.113.10/32) when the service does not need to be public."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "image_repository" {
  description = "Container image repository the instance pulls from."
  type        = string
  default     = "ghcr.io/showrav13/relaybeacon"
}

variable "initial_image_tag" {
  description = "Image tag the instance starts with on first boot. Later deploys change IMAGE_TAG in /opt/relaybeacon/.env through SSM, so this only matters for a fresh instance."
  type        = string
  default     = "v1.0.0"
}

variable "webhook_secret" {
  description = "HMAC secret for verifying incoming webhooks. Pass it through a local tfvars file or TF_VAR_webhook_secret; never commit a real value. Note it is stored in Terraform state and in the instance user data, so protect both."
  type        = string
  default     = ""
  sensitive   = true
}

variable "downstream_url" {
  description = "Downstream ERP endpoint to forward webhooks to. Empty means accept-only mode."
  type        = string
  default     = ""
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention for container logs, in days."
  type        = number
  default     = 14
}

variable "github_repository" {
  description = "GitHub repository allowed to assume the deploy role, in owner/name form."
  type        = string
  default     = "showrav13/relaybeacon"
}

variable "github_environment" {
  description = "GitHub environment allowed to assume the deploy role. The deploy workflow runs in this environment, which keeps deploys tied to the production environment rather than any branch."
  type        = string
  default     = "production"
}

variable "create_github_oidc_provider" {
  description = "Create the GitHub OIDC identity provider. Set to false when the AWS account already has one for token.actions.githubusercontent.com."
  type        = bool
  default     = true
}
