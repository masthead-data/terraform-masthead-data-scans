variable "project" {
  description = "Project holding the scan dataset and running the scheduled queries."
  type        = string
}

variable "location" {
  description = "BigQuery location of the dataset and of every source table."
  type        = string
  default     = "US"
}

variable "dataset" {
  description = "Dataset holding the scan tables. Created by you, with Masthead's service account as a reader; Terraform only reads it."
  type        = string
  default     = "masthead_dq"
}

variable "runner_service_account" {
  description = "Service account the scheduled queries run as: Data Viewer on sources, Data Editor on the dataset, Job User on the project. Required: BigQuery doesn't create scheduled queries with user credentials."
  type        = string
}

variable "managed_by" {
  description = "managed_by label on every resource this configuration manages, and on the scan tables."
  type        = string
  default     = "masthead-datascans"
}

variable "labels" {
  description = "Labels on every Masthead scan, e.g. { team = \"data-platform\" }. A spec's own labels win. Lowercase a-z 0-9 _ - only."
  type        = map(string)
  default     = {}
}

variable "scans_dir" {
  description = "Directory with the scan specs, relative to this configuration."
  type        = string
  default     = "scans"
}

variable "max_process_delay_hours" {
  description = "The longest processing delay Masthead accepts on a scan, in hours (7 days). Don't lower it on deployed scans whose process_delay_hours would no longer fit."
  type        = number
  default     = 168
}
