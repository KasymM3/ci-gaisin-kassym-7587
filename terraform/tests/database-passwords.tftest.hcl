mock_provider "aws" {
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0" }
  }
}

run "generated_database_passwords_match_variant" {
  command = apply

  module {
    source = "./modules/database"
  }

  variables {
    prefix                = "password-policy-test"
    region                = "us-east-1"
    ami                   = "ami-0123456789abcdef0"
    subnet_ids            = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
    hosts                 = { primary = "10.244.21.10", replica = "10.244.22.10" }
    app_cidrs             = ["10.244.11.0/24", "10.244.12.0/24"]
    availability_zones    = ["us-east-1a", "us-east-1b"]
    security_group_id     = "sg-0123456789abcdef0"
    bucket_name           = "password-policy-test"
    instance_profile_name = "password-policy-test"
    parameter_names = {
      admin       = "/test/admin"
      app_ro      = "/test/app-ro"
      app_rw      = "/test/app-rw"
      replication = "/test/replication"
      app-key     = "/test/app-key"
    }
    db_engine               = "postgresql"
    password_min_length     = 16
    password_require_symbol = false
    backup_interval_hours   = 2
    rto_hours               = 1
  }

  assert {
    condition = alltrue([
      for role, password in random_password.database :
      length(password.result) == (role == "app-key" ? 48 : 16) &&
      can(regex("^[A-Za-z0-9]+$", password.result)) &&
      can(regex("[A-Z]", password.result)) &&
      can(regex("[a-z]", password.result)) &&
      can(regex("[0-9]", password.result))
    ])
    error_message = "Each generated credential must meet the variant's length and character rules."
  }
}
