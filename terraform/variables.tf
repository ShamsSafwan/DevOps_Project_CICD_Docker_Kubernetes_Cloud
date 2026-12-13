variable "environment" {
  description = "Deployment environment."
  type        = string

  validation {
    condition     = contains(["staging", "production"], var.environment)
    error_message = "environment must be \"staging\" or \"production\"."
  }
}

variable "region" {
  type    = string
  default = "us-east-1"
}

variable "use_localstack" {
  description = "Point the AWS provider at LocalStack instead of real AWS."
  type        = bool
  default     = false
}

variable "instance_type" {
  type    = string
  default = "t3.micro"
}

variable "ami_id" {
  description = "AMI to use. Leave null on real AWS to look up the latest Amazon Linux 2023."
  type        = string
  default     = null
}

variable "allowed_cidr" {
  description = "CIDR allowed to reach the app port."
  type        = string
  default     = "0.0.0.0/0"
}

variable "image" {
  description = "Container image to run."
  type        = string
  default     = "ghcr.io/shamssafwan/devops-task:0.1.0"
}

variable "app_version" {
  type    = string
  default = "0.1.0"
}

variable "log_retention_days" {
  type    = number
  default = 7
}