locals {
  endpoint = var.use_localstack ? "http://localhost:4566" : null
}

provider "aws" {
  region     = var.region
  access_key = var.use_localstack ? "test" : null
  secret_key = var.use_localstack ? "test" : null

  skip_credentials_validation = var.use_localstack
  skip_metadata_api_check     = var.use_localstack
  skip_requesting_account_id  = var.use_localstack
  s3_use_path_style           = var.use_localstack

  endpoints {
    ec2  = local.endpoint
    iam  = local.endpoint
    logs = local.endpoint
    s3   = local.endpoint
    ssm  = local.endpoint
    sts  = local.endpoint
  }

  default_tags {
    tags = {
      Project     = "devops-task"
      Environment = var.environment
      ManagedBy   = "terraform"
    }
  }
}