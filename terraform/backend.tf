terraform {
  # Partial backend configuration: the bucket, key, region and lock
  # table are supplied at init time from a local backend.hcl file
  # (see backend.hcl.example), so no account-specific values are
  # committed to the repository.
  #
  #   terraform init -backend-config=backend.hcl
  backend "s3" {}
}
