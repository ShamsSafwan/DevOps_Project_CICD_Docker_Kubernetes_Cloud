environment                 = "production"
use_localstack              = true
ami_id                      = "ami-03cf127a"
instance_type               = "t3.small"
log_retention_days          = 30
create_github_oidc_provider = false # already created by the staging state