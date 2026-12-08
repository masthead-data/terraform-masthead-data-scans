# Pure module: no resources, no providers. Normalizes a scan spec, validates it and renders the
# BigQuery SQL. Keeping it pure lets `terraform test` cover the rendering without credentials.

locals {
  # Per frequency: the period the SQL stamps rows with (`start`), the scheduled query's default schedule, the
  # Masthead scan's cron (UTC), whose ticks cut the same periods, and Masthead's history needs:
  # min_points, the periods a series needs before its first analysis, and read_points, the
  # periods Masthead reads on its first run (the analysis start window, at least 14 days). Older history isn't read.
  frequencies = {
    HOURLY         = { hours = 1, min_points = 60, read_points = 336, step = "INTERVAL 1 HOUR", schedule = "every 1 hours from 00:15 to 23:59", cron = "0 * * * *", delay = 1, start = "TIMESTAMP_TRUNC(TS, HOUR)" }
    EVERY_6_HOURS  = { hours = 6, min_points = 14, read_points = 56, step = "INTERVAL 6 HOUR", schedule = "every 6 hours from 00:30 to 23:59", cron = "0 */6 * * *", delay = 3, start = "TIMESTAMP_SUB(TIMESTAMP_TRUNC(TS, HOUR), INTERVAL MOD(EXTRACT(HOUR FROM TS), 6) HOUR)" }
    EVERY_12_HOURS = { hours = 12, min_points = 14, read_points = 28, step = "INTERVAL 12 HOUR", schedule = "every 12 hours from 00:30 to 23:59", cron = "0 */12 * * *", delay = 6, start = "TIMESTAMP_SUB(TIMESTAMP_TRUNC(TS, HOUR), INTERVAL MOD(EXTRACT(HOUR FROM TS), 12) HOUR)" }
    DAILY          = { hours = 24, min_points = 14, read_points = 14, step = "INTERVAL 1 DAY", schedule = "every day 01:00", cron = "0 0 * * *", delay = 12, start = "TIMESTAMP_TRUNC(TS, DAY)" }
    WEEKLY         = { hours = 168, min_points = 16, read_points = 26, step = "INTERVAL 7 DAY", schedule = "every monday 02:00", cron = "0 0 * * MON", delay = 24, start = "TIMESTAMP(DATE_TRUNC(DATE(TS), WEEK(MONDAY)))" }
  }
  severities = ["P1", "P2", "P3", "P4", "P5"]
  max_delay  = try(var.defaults.max_process_delay_hours, 168)

  s    = var.spec
  freq = lookup(local.frequencies, try(local.s.frequency, ""), null)
  h    = try(local.freq.hours, 24)

  name        = try(local.s.name, "")
  description = try(local.s.description, "")
  mode        = try(local.s.mode, "periodic")
  # analysis: Masthead learns the expected range. threshold: each row carries fixed bounds.
  type       = try(local.s.type, "analysis")
  thresholds = local.type == "threshold"
  project    = try(local.s.project, var.defaults.project)
  location   = try(local.s.location, var.defaults.location)
  dataset    = try(local.s.dataset, var.defaults.dataset)
  scan_table = try(local.s.scan_table, "")
  target     = "${local.project}.${local.dataset}.${local.scan_table}"
  sql        = trimspace(try(local.s.metric.sql, ""))

  schedule         = try(local.s.refresh.schedule, try(local.freq.schedule, ""))
  lookback_periods = local.mode == "snapshot" ? 1 : try(local.s.refresh.lookback_periods, 1)
  # Periods a date waits before it's complete (a time offset): each run computes the periods that are due, that
  # many periods back, instead of the periods that just closed.
  offset_periods   = try(local.s.refresh.offset_periods, 0)
  min_points       = try(local.freq.min_points, 14)
  read_points      = try(local.freq.read_points, 14)
  backfill_periods = try(local.s.refresh.backfill_periods, local.read_points)

  table_references = try(local.s.series.table_references, [])
  rule_names       = try(local.s.series.rule_names, [])
  has_series       = try(local.s.series, null) != null

  # Per-series settings written on every row: the limits (threshold scans), the sensitivity of a learned range
  # (analysis scans) and the severity. Explicit pairs can set them per series; otherwise the spec's apply.
  sensitivity = try(local.s.sensitivity, null)

  # Monitored series: explicit pairs or every table x rule combination. Rows the metric returns for other series
  # are dropped; a series without a row in a period stays missing.
  pairs = can(local.s.series.pairs) ? [
    for p in local.s.series.pairs : {
      table_reference = p.table_reference
      rule_name       = p.rule_name
      lower           = try(p.lower, null)
      upper           = try(p.upper, null)
      sensitivity     = try(p.sensitivity, local.sensitivity)
      severity        = try(p.severity, local.severity)
    }
    ] : [
    for c in setproduct(local.table_references, local.rule_names) : {
      table_reference = c[0], rule_name = c[1], lower = null, upper = null, sensitivity = local.sensitivity, severity = local.severity
    }
  ]
  series_count = length(local.pairs)

  # Masthead scan settings. masthead.enabled: false deploys only the table and the scheduled query.
  masthead_enabled = try(local.s.masthead.enabled, true) && local.freq != null
  masthead_cron    = try(local.freq.cron, null)
  masthead_type    = local.thresholds ? "ANALYSIS_WITH_THRESHOLD" : "ANALYSIS"
  active           = try(local.s.active, true)
  severity         = try(local.s.severity, null)
  # The scheduled query writes a period's row offset_periods after the period closes, so by default Masthead waits
  # that much longer too. A shorter wait checks the period before its row exists and reports it as missing.
  offset_hours  = local.offset_periods * local.h
  default_delay = try(local.freq.delay, 12) + local.offset_hours
  process_delay = try(local.s.process_delay_hours, local.default_delay)
  # Labels for every scan (var.labels), then the spec's own, then managed_by.
  labels = merge(
    { for k, v in try(var.defaults.labels, {}) : k => tostring(v) },
    { for k, v in try(local.s.labels, {}) : k => tostring(v) },
    { managed_by = replace(lower(var.defaults.managed_by), "/[^a-z0-9_-]/", "_") },
  )

  quote = {
    for v in distinct(flatten([for p in local.pairs : [p.table_reference, p.rule_name]])) :
    v => format("'%s'", replace(replace(v, "\\", "\\\\"), "'", "\\'"))
  }
  series_rows = [
    for p in local.pairs : format("(%s, %s, %s, %s, %s, %s)", local.quote[p.table_reference], local.quote[p.rule_name],
      p.lower == null ? "NULL" : tostring(p.lower), p.upper == null ? "NULL" : tostring(p.upper),
    p.sensitivity == null ? "NULL" : tostring(p.sensitivity), p.severity == null ? "NULL" : "'${p.severity}'")
  ]

  # Window of closed periods, end-exclusive: [start - n periods, start), start = start of the current period
  # (offset_periods back). The backfill also writes the refresh window, so the Masthead scan, which is created right
  # after the backfill, has a row for every period. The two windows overlap, so the scheduled query must not run
  # while the backfill runs: two MERGEs that insert the same rows at the same time both insert them. The data-scan
  # module creates the scheduled query only after the backfill job is done.
  shifted = { for k, ts in { refresh = "@run_time", backfill = "CURRENT_TIMESTAMP()" } :
    k => local.offset_periods > 0 ? "TIMESTAMP_SUB(${ts}, INTERVAL ${local.offset_periods * local.h} HOUR)" : ts
  }
  windows = {
    refresh = { now = local.shifted.refresh, n = local.lookback_periods }
    # a snapshot can't measure the past: its backfill is the snapshot the scheduled query would take now, which
    # gives Masthead the rows it needs to create the scan
    backfill = local.mode == "snapshot" ? { now = "CURRENT_TIMESTAMP()", n = 1 } : { now = local.shifted.backfill, n = local.backfill_periods }
  }
  bounds = {
    for k, w in local.windows : k => {
      to     = replace(try(local.freq.start, "TS"), "TS", w.now)
      from   = "TIMESTAMP_SUB(${replace(try(local.freq.start, "TS"), "TS", w.now)}, INTERVAL ${w.n * local.h} HOUR)"
      period = "TIMESTAMP_SUB(${replace(try(local.freq.start, "TS"), "TS", w.now)}, INTERVAL ${local.h} HOUR)"
    }
  }

  selects = {
    for k, b in local.bounds : k => templatefile("${path.module}/templates/select.sql.tftpl", {
      metric = replace(replace(replace(replace(replace(local.sql,
        "{{from_date}}", "DATE(${b.from})"),
        "{{to_date}}", "DATE(${b.to})"),
        "{{from}}", b.from),
        "{{to}}", b.to),
      "{{period}}", b.period)
      has_series  = local.has_series
      thresholds  = local.thresholds
      snapshot    = local.mode == "snapshot"
      from        = b.from
      to          = b.to
      period      = b.period
      step        = try(local.freq.step, "INTERVAL 1 DAY")
      series      = local.series_rows
      sensitivity = local.sensitivity == null ? "NULL" : tostring(local.sensitivity)
      severity    = local.severity == null ? "NULL" : "'${local.severity}'"
    })
  }

  merges = {
    for k, b in local.bounds : k => templatefile("${path.module}/templates/merge.sql.tftpl", {
      target     = local.target
      select     = local.selects[k]
      from       = b.from
      managed_by = var.defaults.managed_by
      label      = local.labels.managed_by
      name       = replace(local.name, "\"", "'")
    })
  }

  errors = compact([
    length(local.name) < 1 || length(local.name) > 100 ? "name: required, 1-100 characters" : "",
    local.description == "" ? "description: required" : "",
    local.freq == null ? "frequency: one of ${join(", ", keys(local.frequencies))}" : "",
    can(regex("^[a-z][a-z0-9_]*$", local.scan_table)) ? "" : "scan_table: required, lowercase snake_case",
    contains(["periodic", "snapshot"], local.mode) ? "" : "mode: periodic or snapshot",
    contains(["analysis", "threshold"], local.type) ? "" : "type: analysis or threshold",
    local.thresholds && local.has_series && alltrue([for p in local.pairs : p.lower == null && p.upper == null]) ? "series.pairs: a threshold scan needs lower or upper on its series" : "",
    local.sql == "" ? "metric.sql: required" : "",
    local.mode == "periodic" && !can(regex("\\{\\{(from|to)(_date)?\\}\\}", local.sql)) ? "metric.sql: filter the source with {{from}}/{{to}} or {{from_date}}/{{to_date}}" : "",
    local.mode == "snapshot" && !strcontains(local.sql, "{{period}}") ? "metric.sql: snapshot scans stamp rows with {{period}}" : "",
    local.mode == "periodic" && local.backfill_periods < local.min_points ? "refresh.backfill_periods: Masthead's first analysis needs ${local.min_points} periods of history" : "",
    local.has_series && local.series_count == 0 ? "series: needs table_references and rule_names" : "",
    local.process_delay < 0 || local.process_delay > local.max_delay ? "process_delay_hours: 0-${local.max_delay}, got ${local.process_delay}${can(local.s.process_delay_hours) ? "" : " (the default: ${try(local.freq.delay, 12)} plus offset_periods x ${local.h})"}" : "",
    local.offset_periods > 0 && local.process_delay <= local.offset_hours ? "process_delay_hours: more than ${local.offset_hours} with offset_periods ${local.offset_periods}, or Masthead checks each period before the scheduled query writes it" : "",
    local.severity == null || contains(local.severities, coalesce(local.severity, "-")) ? "" : "severity: one of ${join(", ", local.severities)}",
    length(local.labels) > 64 ? "labels: at most 64" : "",
    join(", ", [for k, v in local.labels : "labels.${k}: keys start with a letter, then up to 62 of a-z 0-9 _ -" if !can(regex("^[a-z][a-z0-9_-]{0,62}$", k))]),
    join(", ", [for k, v in local.labels : "labels.${k}: values are up to 63 of a-z 0-9 _ - (no emails)" if !can(regex("^[a-z0-9_-]{0,63}$", v))]),
    join(", ", distinct([for p in local.pairs : "series: severity ${p.severity} is not one of ${join(", ", local.severities)}" if p.severity != null && p.severity != local.severity && !contains(local.severities, coalesce(p.severity, "-"))])),
  ])

  warnings = compact([
    local.mode == "snapshot" ? "snapshot mode: no history to backfill, results start after ${local.min_points} periods" : "",
    local.mode == "periodic" && local.backfill_periods > local.read_points ? "refresh.backfill_periods: Masthead reads only the last ${local.read_points} periods on its first run; older history isn't used" : "",
    local.has_series ? "" : "no series list: every row the metric returns is kept",
    local.thresholds && !local.has_series ? "threshold scan without series: metric.sql must return lower_threshold and upper_threshold" : "",
  ])
}
