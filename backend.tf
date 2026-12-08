# State lives in a bucket of yours. The bucket is set at init:
#   terraform init -backend-config="bucket=<bucket>"
terraform {
  backend "gcs" {
    prefix = "masthead/terraform-state"
  }
}
