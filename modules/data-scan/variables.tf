variable "spec" {
  description = "One scan spec, as decoded from scans/*.yaml."
  type        = any
}

variable "defaults" {
  description = "Shared settings: project, location, dataset, managed_by, labels."
  type = object({
    project    = string
    location   = string
    dataset    = string
    managed_by = string
    # Masthead's limit on process_delay_hours
    max_process_delay_hours = optional(number, 168)
    # labels on every scan; a spec's labels win
    labels = optional(map(string), {})
  })
}

variable "runner_service_account" {
  description = "Service account the scheduled query runs as."
  type        = string
}

variable "backfill_timeout_seconds" {
  description = "How long to wait for the backfill job before failing."
  type        = number
  default     = 1800
}
