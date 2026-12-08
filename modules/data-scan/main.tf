terraform {
  required_providers {
    google   = { source = "hashicorp/google" }
    masthead = { source = "masthead-data/masthead" }
  }
}

module "sql" {
  source   = "../scan-sql"
  spec     = var.spec
  defaults = var.defaults
}

locals {
  labels = { managed_by = module.sql.labels.managed_by }
}

# BigQuery never reuses a job ID, even for a job Terraform no longer tracks (a removed and re-added spec, a destroy
# and apply). So the backfill's job ID carries this key, a random ID made again whenever the backfill SQL changes.
# To rerun a backfill without changing the spec: terraform apply -replace='module.scan["<spec>"].terraform_data.backfill_key'
resource "terraform_data" "backfill_key" {
  triggers_replace = [sha1(module.sql.backfill_sql)]
}

# One-off history backfill (a snapshot scan's first snapshot). It also creates the scan table, which Masthead needs,
# with rows, before the scan can be created. MERGE is idempotent, so a new job is safe. The table isn't a Terraform
# resource: the queries create it, and it stays when a scan is removed, with its history.
resource "google_bigquery_job" "backfill" {
  project  = module.sql.project
  location = module.sql.location
  job_id   = "masthead_dq_backfill_${module.sql.scan_table}_${substr(replace(terraform_data.backfill_key.id, "-", ""), 0, 12)}"
  labels   = local.labels

  query {
    query              = module.sql.backfill_sql
    use_legacy_sql     = false
    create_disposition = ""
    write_disposition  = ""
  }

  lifecycle {
    precondition {
      condition     = length(module.sql.errors) == 0
      error_message = "Invalid spec \"${module.sql.name}\": ${join("; ", module.sql.errors)}"
    }
  }
}

# The google provider returns as soon as BigQuery accepts the backfill job, not when it finishes. Masthead creates
# a scan only on a table with rows, so wait for the job before creating the scan and the scheduled query. The
# scheduled query runs right away when it's created and recomputes periods that the backfill also writes, so it must
# not run before the backfill is done. Needs the bq CLI (Google Cloud CLI) where Terraform runs, signed in as the
# identity Terraform uses: the job belongs to that identity, and bq can't read another identity's job without
# bigquery.jobs.get on the project.
resource "terraform_data" "backfill_done" {
  triggers_replace = [google_bigquery_job.backfill.job_id]

  provisioner "local-exec" {
    command = "bq wait --project_id=${module.sql.project} --location=${module.sql.location} ${google_bigquery_job.backfill.job_id} ${var.backfill_timeout_seconds}"
  }
}

# Scheduled refresh: recomputes the last lookback periods after each period closes (and creates the table if it's
# missing).
resource "google_bigquery_data_transfer_config" "refresh" {
  project              = module.sql.project
  location             = module.sql.location
  display_name         = "masthead_dq ${module.sql.scan_table} refresh"
  data_source_id       = "scheduled_query"
  schedule             = module.sql.schedule
  service_account_name = var.runner_service_account

  params = {
    query = module.sql.refresh_sql
  }

  depends_on = [terraform_data.backfill_done]

  lifecycle {
    precondition {
      condition     = length(module.sql.errors) == 0
      error_message = "Invalid spec \"${module.sql.name}\": ${join("; ", module.sql.errors)}"
    }
  }
}

# The Masthead scan. Its cron cuts the same periods the SQL stamps rows with, and it's checked
# process_delay_hours after each period closes, once the scheduled query has refreshed it.
resource "masthead_data_scan" "this" {
  count               = module.sql.masthead_enabled ? 1 : 0
  name                = module.sql.name
  description         = module.sql.description
  table               = module.sql.target
  schedule            = module.sql.masthead_cron
  type                = module.sql.masthead_type
  severity            = module.sql.severity
  labels              = module.sql.labels
  process_delay_hours = module.sql.process_delay_hours
  active              = module.sql.active

  # the create dry run reads the backfilled rows
  depends_on = [terraform_data.backfill_done]
}
