terraform {
  required_version = ">= 1.6"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 6.0"
    }
    masthead = {
      source = "masthead-data/masthead"
      # The version that adds masthead_data_scan.
      version = ">= 0.4.0"
    }
  }
}

provider "google" {
  project = var.project
}

# Reads the API token from MASTHEAD_API_TOKEN.
provider "masthead" {}
