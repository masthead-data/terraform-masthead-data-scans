terraform {
  required_version = ">= 1.6"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 6.0"
    }
    masthead = {
      source = "masthead-data/masthead"
      # 0.4.1: creating a masthead_data_scan waits while its table has no rows.
      version = ">= 0.4.1"
    }
  }
}

provider "google" {
  project = var.project
}

# Reads the API token from MASTHEAD_API_TOKEN.
provider "masthead" {}
