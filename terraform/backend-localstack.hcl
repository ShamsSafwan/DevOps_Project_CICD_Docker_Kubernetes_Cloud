# Remote state in S3 (LocalStack here). Pass the per-environment key at init:
#   terraform init -backend-config=backend-localstack.hcl -backend-config="key=staging/terraform.tfstate"
bucket       = "devops-task-tfstate"
region       = "us-east-1"
use_lockfile = true # S3-native state locking (Terraform >= 1.10), no DynamoDB table needed

access_key                  = "test"
secret_key                  = "test"
skip_credentials_validation = true
skip_metadata_api_check     = true
skip_requesting_account_id  = true
skip_region_validation      = true
use_path_style              = true

endpoints = {
  s3 = "http://localhost:4566"
}