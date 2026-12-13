terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  # Remote state in S3. Bucket, region and credentials come from backend-localstack.hcl;
  # the state key is set per environment at init time.
  backend "s3" {}
}