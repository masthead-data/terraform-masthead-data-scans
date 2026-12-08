locals {
  # One module instance per YAML file, keyed by file name: renaming a file re-creates the scan.
  specs = {
    for f in fileset("${path.module}/${var.scans_dir}", "*.yaml") :
    trimsuffix(f, ".yaml") => yamldecode(file("${path.module}/${var.scans_dir}/${f}"))
  }

  defaults = {
    project    = var.project
    location   = var.location
    dataset    = var.dataset
    managed_by = var.managed_by
    labels     = var.labels

    max_process_delay_hours = var.max_process_delay_hours
  }
}

# The dataset must exist, in the configured location. Creating it and granting Masthead read access to it are up to
# you (see the README); this configuration manages neither.
data "google_bigquery_dataset" "dq" {
  project    = var.project
  dataset_id = var.dataset

  lifecycle {
    postcondition {
      condition     = upper(self.location) == upper(var.location)
      error_message = "Dataset ${var.project}.${var.dataset} is in ${self.location}, not ${var.location}."
    }
  }
}

module "scan" {
  source   = "./modules/data-scan"
  for_each = local.specs

  spec                   = each.value
  defaults               = local.defaults
  runner_service_account = var.runner_service_account

  depends_on = [data.google_bigquery_dataset.dq]
}

check "unique_scan_names" {
  assert {
    condition     = length(distinct([for s in local.specs : s.name])) == length(local.specs)
    error_message = "Two specs share a scan name; Masthead scan names are unique per tenant."
  }
}
