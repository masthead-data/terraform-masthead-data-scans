# Runs without credentials: the module has no resources or providers.
#   cd modules/scan-sql && terraform init && terraform test

variables {
  defaults = { project = "my-project", location = "US", dataset = "masthead_dq", managed_by = "masthead-datascans" }
}

run "daily_breakdown_inside_table" {
  command = plan
  variables { spec = yamldecode(file("../../examples/orders_by_status.yaml")) }

  assert {
    condition     = length(output.errors) == 0 && output.series_count == 5
    error_message = join("; ", output.errors)
  }
  assert {
    condition     = output.target == "my-project.masthead_dq.orders_by_status"
    error_message = "wrong target"
  }
  assert {
    condition     = strcontains(output.refresh_sql, "INTERVAL 72 HOUR") && strcontains(output.refresh_sql, "@run_time")
    error_message = "refresh should cover 3 closed days from @run_time"
  }
  assert {
    condition     = strcontains(output.backfill_sql, "INTERVAL 336 HOUR") && strcontains(output.backfill_sql, "CURRENT_TIMESTAMP()")
    error_message = "backfill should start 14 days back, what Masthead reads on its first run"
  }
  assert {
    condition     = strcontains(output.backfill_sql, "< TIMESTAMP_TRUNC(CURRENT_TIMESTAMP(), DAY)") && !strcontains(output.backfill_sql, "INTERVAL 72 HOUR")
    error_message = "backfill should write the refresh window (3 days) too, up to the current day"
  }
  assert {
    condition     = strcontains(output.refresh_sql, "CAST(m.`timestamp` AS TIMESTAMP) >= TIMESTAMP_SUB(TIMESTAMP_TRUNC(@run_time, DAY), INTERVAL 72 HOUR)") && strcontains(output.refresh_sql, "CAST(m.`timestamp` AS TIMESTAMP) < TIMESTAMP_TRUNC(@run_time, DAY)")
    error_message = "refresh should keep only rows inside its window"
  }
  assert {
    condition     = !strcontains(output.refresh_sql, "{{")
    error_message = "unreplaced placeholder"
  }
  assert {
    condition     = output.masthead_enabled && output.process_delay_hours == 12 && output.schedule == "every day 01:30"
    error_message = "daily defaults"
  }
  assert {
    condition     = output.masthead_cron == "0 0 * * *" && output.masthead_type == "ANALYSIS" && output.severity == null && output.labels == { managed_by = "masthead-datascans" }
    error_message = "daily scan: midnight UTC cron, analysis, no severity, managed_by label"
  }
}

run "several_metrics_per_table" {
  command = plan
  variables { spec = yamldecode(file("../../examples/order_items_daily_volume.yaml")) }

  assert {
    condition     = length(output.errors) == 0 && output.series_count == 2
    error_message = "two series, row_count and revenue: ${join("; ", output.errors)}"
  }
}

run "threshold_with_per_series_limits" {
  command = plan
  variables { spec = yamldecode(file("../../examples/order_items_null_rates.yaml")) }

  assert {
    condition     = length(output.errors) == 0 && output.masthead_type == "ANALYSIS_WITH_THRESHOLD" && output.severity == "P2"
    error_message = join("; ", output.errors)
  }
  assert {
    condition     = strcontains(output.refresh_sql, "'null_pct | product_id', NULL, 0") && strcontains(output.refresh_sql, "'P3'")
    error_message = "per-series limit and severity written on the rows"
  }
}

run "ratio_with_join" {
  command = plan
  variables { spec = yamldecode(file("../../examples/order_items_orphan_products.yaml")) }

  assert {
    condition     = length(output.errors) == 0 && output.masthead_type == "ANALYSIS"
    error_message = join("; ", output.errors)
  }
}

run "shared_labels_then_spec_labels" {
  command = plan
  variables {
    defaults = { project = "my-project", location = "US", dataset = "masthead_dq", managed_by = "masthead-datascans", labels = { team = "data-platform", domain = "sales" } }
    spec     = merge(yamldecode(file("../../examples/order_items_daily_volume.yaml")), { labels = { domain = "ecommerce" } })
  }

  assert {
    condition     = output.labels == { team = "data-platform", domain = "ecommerce", managed_by = "masthead-datascans" }
    error_message = "labels: shared, overridden by the spec, plus managed_by"
  }
}

run "labels_and_emails" {
  command = plan
  variables {
    spec = merge(yamldecode(file("../../examples/order_items_daily_volume.yaml")), {
      severity = "High"
      labels   = { owner = "data.owner@example.com" }
    })
  }

  assert {
    condition     = length(output.errors) == 2 && anytrue([for e in output.errors : strcontains(e, "no emails")])
    error_message = "expected a severity error and a label value error: ${join("; ", output.errors)}"
  }
}

run "snapshot_backfills_one_period" {
  command = plan
  variables { spec = yamldecode(file("../../examples/products_snapshot_6h.yaml")) }

  assert {
    condition     = length(output.errors) == 0 && output.masthead_enabled
    error_message = "snapshot: valid, Masthead scan created on the first apply"
  }
  assert {
    condition     = strcontains(output.backfill_sql, "TIMESTAMP_SUB(TIMESTAMP_SUB(TIMESTAMP_TRUNC(CURRENT_TIMESTAMP(), HOUR), INTERVAL MOD(EXTRACT(HOUR FROM CURRENT_TIMESTAMP()), 6) HOUR), INTERVAL 6 HOUR) AS `timestamp`")
    error_message = "snapshot backfill: the snapshot of the period that just closed, taken now"
  }
  assert {
    condition     = strcontains(output.refresh_sql, "MOD(EXTRACT(HOUR FROM @run_time), 6)")
    error_message = "6-hour period floor"
  }
}

run "refresh_computes_the_due_period" {
  command = plan
  variables {
    spec = merge(yamldecode(file("../../examples/order_items_daily_volume.yaml")), {
      refresh = { schedule = "every day 05:00", lookback_periods = 1, offset_periods = 2, backfill_periods = 14 }
    })
  }

  assert {
    condition     = strcontains(output.refresh_sql, "TIMESTAMP_SUB(@run_time, INTERVAL 48 HOUR)") && strcontains(output.refresh_sql, "INTERVAL 24 HOUR")
    error_message = "offset 2: one day per run, ending 2 days before the run"
  }
  assert {
    condition     = strcontains(output.backfill_sql, "< TIMESTAMP_TRUNC(TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 48 HOUR), DAY)")
    error_message = "backfill: same offset, through the refreshed day"
  }
  assert {
    condition     = length(output.errors) == 0 && output.process_delay_hours == 60
    error_message = "offset 2: Masthead waits 2 more days, 12 + 48 hours: ${join("; ", output.errors)}"
  }
}

run "delay_shorter_than_offset" {
  command = plan
  variables {
    spec = merge(yamldecode(file("../../examples/order_items_daily_volume.yaml")), {
      refresh             = { lookback_periods = 1, offset_periods = 2 }
      process_delay_hours = 24
    })
  }

  assert {
    condition     = anytrue([for e in output.errors : strcontains(e, "more than 48 with offset_periods 2")])
    error_message = "a delay that ends before the scheduled query writes the period: an error"
  }
}

run "offset_default_delay_over_limit" {
  command = plan
  variables {
    spec = merge(yamldecode(file("../../examples/orders_weekly.yaml")), { refresh = { offset_periods = 1 } })
  }

  assert {
    condition     = anytrue([for e in output.errors : strcontains(e, "got 192 (the default: 24 plus offset_periods x 168)")])
    error_message = "weekly offset 1: the default delay is over 168 hours"
  }
}

run "weekly_scan_on_mondays" {
  command = plan
  variables { spec = yamldecode(file("../../examples/orders_weekly.yaml")) }

  assert {
    condition     = length(output.errors) == 0 && output.masthead_enabled && output.masthead_cron == "0 0 * * MON"
    error_message = "weekly: valid, Masthead scan with Monday periods"
  }
}

run "six_hours_needs_14_periods" {
  command = plan
  variables {
    spec = merge(yamldecode(file("../../examples/order_items_daily_volume.yaml")), {
      frequency = "EVERY_6_HOURS"
      refresh   = { lookback_periods = 2, backfill_periods = 14 }
    })
  }

  assert {
    condition     = length(output.errors) == 0 && strcontains(output.backfill_sql, "INTERVAL 84 HOUR")
    error_message = "6 hours: 14 periods (3.5 days) are enough: ${join("; ", output.errors)}"
  }
}

run "six_hours_default_backfill" {
  command = plan
  variables {
    spec = merge(yamldecode(file("../../examples/order_items_daily_volume.yaml")), { frequency = "EVERY_6_HOURS" })
  }

  assert {
    condition     = length(output.errors) == 0 && strcontains(output.backfill_sql, "INTERVAL 336 HOUR")
    error_message = "6 hours: by default 56 periods, the 14 days Masthead reads on its first run"
  }
}

run "too_little_history" {
  command = plan
  variables {
    spec = merge(yamldecode(file("../../examples/orders_weekly.yaml")), { refresh = { backfill_periods = 15 } })
  }

  assert {
    condition     = anytrue([for e in output.errors : strcontains(e, "needs 16 periods")])
    error_message = "weekly: the first analysis needs 16 weeks"
  }
}

run "history_masthead_does_not_read" {
  command = plan
  variables {
    spec = merge(yamldecode(file("../../examples/order_items_daily_volume.yaml")), { refresh = { backfill_periods = 60 } })
  }

  assert {
    condition     = length(output.errors) == 0 && anytrue([for w in output.warnings : strcontains(w, "reads only the last 14 periods")])
    error_message = "daily backfill beyond 14 days: a warning"
  }
}

run "dynamic_series_from_grouping_sets" {
  command = plan
  variables { spec = yamldecode(file("../../examples/inventory_stock_hierarchy.yaml")) }

  assert {
    condition     = length(output.errors) == 0 && output.series_count == 0 && strcontains(output.refresh_sql, "GROUPING SETS")
    error_message = "no series list: every row the query returns is kept: ${join("; ", output.errors)}"
  }
}

run "invalid_spec_reports_errors" {
  command = plan
  variables {
    spec = { name = "x", frequency = "MONTHLY", scan_table = "Bad Name", metric = { sql = "SELECT 1" } }
  }

  assert {
    condition     = length(output.errors) >= 4
    error_message = "expected errors for description, frequency, scan_table and missing window"
  }
}
