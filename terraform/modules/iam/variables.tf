variable "prefix" {
  type = string
}

variable "region" {
  type = string
}

variable "bucket_arn" {
  type = string
}

variable "join_token_name" {
  type = string
}

variable "database_parameter_names" {
  type = map(string)
}

variable "database_primary_ip" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "github_oidc_subject_prefix" {
  type = string
}

variable "github_branch" {
  type = string
}

variable "github_oidc_provider_arn" {
  type = string
}

variable "image_repository_arn" {
  type = string
}
