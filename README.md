# Masthead data scans with Terraform

This configuration turns your data quality checks into Masthead data scans. You write each check as a BigQuery SQL query; Terraform runs it as a scheduled query in your project, writes one value per period to a metric table in a dataset of yours (`masthead_dq` by default), and creates the Masthead data scan that checks that table and opens incidents. Terraform shows every change as a plan before it applies.

## What is where

| Path | What it is | Who edits it |
| --- | --- | --- |
| [terraform.tfvars.example](terraform.tfvars.example) | Settings for your environment: project, runner service account, location, dataset, labels | You, once (copy to `terraform.tfvars`) |
| [scans/](scans/) | Your scan specs, one YAML file per scan. Empty by default | You |
| [examples/](examples/) | One scan spec per kind of scan, on the public `bigquery-public-data.thelook_ecommerce` dataset | Reference |
| [main.tf](main.tf), [variables.tf](variables.tf), [outputs.tf](outputs.tf), [versions.tf](versions.tf), [backend.tf](backend.tf) | The configuration | Rarely |
| [modules/](modules/) | `scan-sql` validates a spec and renders its SQL; `data-scan` creates one scan's resources | Rarely |

## What gets created

Per spec:

| Resource | What it does |
| --- | --- |
| A BigQuery scheduled query | On the spec's `refresh.schedule`, as your runner service account: recomputes the last `lookback_periods` closed periods into the scan's table with a `MERGE`, creating the table if it's missing |
| A one-off BigQuery backfill job | Creates the table and writes the last `backfill_periods` closed periods, the scheduled query's window included: Masthead creates a scan only on a table that has rows, and analyses a series once it has enough history (see [History](#history)). Terraform waits for it to finish before creating the scheduled query and the scan |
| A Masthead data scan | Checks the table on the spec's frequency, with its type (learned range or fixed limits), severity and labels |

Each scan table has one row per monitored table, metric (`rule_name`) and period, with the check's settings on every row: `lower_threshold` and `upper_threshold` (fixed limits), `sensitivity` (learned ranges) and `severity`. A changed setting is written to the recomputed periods, and older periods keep the setting they were checked with.

The tables aren't Terraform resources, so removing a scan keeps its table and history.

### Before you start

This configuration doesn't create datasets or manage permissions. You need:

- **A dataset for the scan tables** (`masthead_dq` by default) in `project`, in the same location as your source tables.
- **Masthead's read access to it:** BigQuery Data Viewer on that dataset for your Masthead data scan service account (shown in Masthead's settings). Masthead reads only this dataset, never your source tables.
- **A runner service account** for the scheduled queries, with Data Viewer on the source datasets, Data Editor on the scan dataset and Job User on the project. Whoever applies needs Service Account User on it.
- **The Google Cloud CLI** (`gcloud` and `bq`) where Terraform runs, signed in as the identity Terraform uses: Terraform uses `bq wait` to wait for backfill jobs, and `bq` can read another identity's job only with `bigquery.jobs.get` on the project (BigQuery Resource Viewer).
- **A bucket for the Terraform state**, and a **Masthead API token**. To keep the state on your machine instead, delete `backend.tf` and run `terraform init` without `-backend-config`.

## Writing a scan

Add one YAML file per scan to [scans/](scans/). A spec has a name, a frequency, a scan table, a metric SQL query and, optionally, its series and limits:

```yaml
name: Order items daily volume                # Masthead scan name, unique in your tenant
description: Daily order item rows and revenue in thelook_ecommerce.order_items
frequency: DAILY                              # HOURLY, EVERY_6_HOURS, EVERY_12_HOURS, DAILY or WEEKLY
scan_table: order_items_daily_volume          # -> <project>.<dataset>.order_items_daily_volume
refresh:
  schedule: every day 01:30                   # when the scheduled query runs (BigQuery schedule syntax, UTC)
  lookback_periods: 3                         # closed periods recomputed on every run
series:                                       # the table x rule combinations to keep; a period without a row stays missing
  table_references: [bigquery-public-data.thelook_ecommerce.order_items]
  rule_names: [row_count, revenue]
metric:
  sql: |                                      # returns table_reference, rule_name, timestamp, value
    SELECT
      'bigquery-public-data.thelook_ecommerce.order_items' AS table_reference,
      metric AS rule_name, ts AS `timestamp`, value
    FROM (
      SELECT TIMESTAMP_TRUNC(created_at, DAY) AS ts,
        CAST(COUNT(*) AS FLOAT64) AS row_count, CAST(SUM(sale_price) AS FLOAT64) AS revenue
      FROM `bigquery-public-data.thelook_ecommerce.order_items`
      WHERE created_at >= {{from}} AND created_at < {{to}}
      GROUP BY ts
    )
    UNPIVOT (value FOR metric IN (row_count, revenue))
```

`{{from_date}}`/`{{to_date}}` (DATE) and `{{from}}`/`{{to}}` (TIMESTAMP) are the closed periods being computed, end exclusive; always filter the source with them so a run reads only those periods. Rows with a `timestamp` outside those periods are dropped. `table_reference` should be the `project.dataset.table` the metric is about, so an incident names that table.

### Spec reference

| Field | Required | What it does |
| --- | --- | --- |
| `name` | Yes | Masthead scan name, 1-100 characters, unique in the tenant. Changing it replaces the scan |
| `description` | Yes | Shown on the scan in Masthead |
| `frequency` | Yes | Period length. Sets the Masthead schedule: `DAILY` is `0 0 * * *`, `WEEKLY` is `0 0 * * MON` (UTC) |
| `scan_table` | Yes | Table name in the scan dataset, lowercase snake_case |
| `metric.sql` | Yes | The metric query, see above |
| `type` | No | `analysis` (default): Masthead learns each series' normal range. `threshold`: fixed `lower`/`upper` per series |
| `series` | No | `table_references` × `rule_names`, or explicit `pairs` with `lower`, `upper`, `sensitivity`, `severity` per series. Without it, every row the query returns is kept |
| `severity` | No | `P1` (highest) to `P5`: the severity of the scan's incidents |
| `labels` | No | Labels on the Masthead scan, added to `var.labels` (the spec wins on the same key). Lowercase values only, no emails. `managed_by` is always added |
| `refresh.schedule` | No | Scheduled query schedule. Defaults per frequency, e.g. `every day 01:00` for `DAILY` |
| `refresh.lookback_periods` | No | Periods recomputed per run, default 1 |
| `refresh.offset_periods` | No | Periods a date waits until its data is complete: with 2, each run computes the period two periods back. Adds as many periods to the default `process_delay_hours` |
| `refresh.backfill_periods` | No | History written at creation. Defaults to what Masthead reads on its first run; see [History](#history) |
| `process_delay_hours` | No | Hours after a period closes before Masthead checks it, up to 168. Default: 12 for `DAILY` (per frequency), plus `offset_periods` periods. With `offset_periods`, it must be longer than those periods, or Masthead checks a period before the scheduled query writes it |
| `active` | No | `false` pauses the Masthead scan |
| `mode: snapshot` | No | For tables without a usable date: each run measures the table as it is and stamps the row with `{{period}}`. History can't be backfilled: the first apply takes one snapshot, and results start after the periods in [History](#history) |
| `masthead.enabled` | No | `false` deploys the table and scheduled query without the Masthead scan |
| `project`, `dataset`, `location` | No | Override where this scan's table lives |

### Examples

All on [`bigquery-public-data.thelook_ecommerce`](https://console.cloud.google.com/marketplace/product/bigquery-public-data/thelook-ecommerce) (US), which gets new orders every day, so you can deploy them as they are to try the setup.

| Example | Shows |
| --- | --- |
| [orders_by_status.yaml](examples/orders_by_status.yaml) | A breakdown inside one table, one series per value |
| [order_items_daily_volume.yaml](examples/order_items_daily_volume.yaml) | Several metrics per table |
| [order_items_null_rates.yaml](examples/order_items_null_rates.yaml) | Fixed limits and severity per series (null rates per column) |
| [order_items_orphan_products.yaml](examples/order_items_orphan_products.yaml) | Referential integrity as a ratio, on a per-10,000 scale |
| [orders_weekly.yaml](examples/orders_weekly.yaml) | Weekly periods |
| [inventory_stock_hierarchy.yaml](examples/inventory_stock_hierarchy.yaml) | About 35,000 series from one `GROUP BY GROUPING SETS` query: four levels, values from the data |
| [products_snapshot_6h.yaml](examples/products_snapshot_6h.yaml) | A snapshot every 6 hours, for a table without a usable date |

To try them, set `scans_dir = "examples"`. Volume, freshness and schema changes need no spec: Masthead monitors them natively on every table.

### History

Masthead analyses a series once it has a minimum number of periods, and on a scan's first run it reads a fixed window back; older rows aren't read. The backfill writes that window by default, so results start with the scan's first check:

| Frequency | First analysis needs | Masthead reads on its first run (default `backfill_periods`) |
| --- | --- | --- |
| `HOURLY` | 60 periods (2.5 days) | 336 periods (14 days) |
| `EVERY_6_HOURS` | 14 periods (3.5 days) | 56 periods (14 days) |
| `EVERY_12_HOURS` | 14 periods (7 days) | 28 periods (14 days) |
| `DAILY` | 14 periods (14 days) | 14 periods (14 days) |
| `WEEKLY` | 16 periods (16 weeks) | 26 periods (26 weeks) |

A smaller `backfill_periods` down to the minimum is fine and cheaper; less than the minimum stops the plan, and more than Masthead reads is only a warning. The learned range keeps improving as history accumulates after that.

## Running it

```bash
cp terraform.tfvars.example terraform.tfvars        # fill in the placeholders
export MASTHEAD_API_TOKEN=...
terraform init -backend-config="bucket=<state bucket>"
terraform plan -out=plan.tfplan                    # review, then
terraform apply plan.tfplan
```

After adding or changing a spec, run `plan` and `apply` again. The `scans` output lists every scan with its table and Masthead scan ID; `warnings` lists specs that need attention.

`terraform plan` shows the SQL each scheduled query and backfill job will run (`params.query` and `query.query`). In a scheduled query, `@run_time` is its run time; to check one against your tables, run it with `bq query --dry_run --use_legacy_sql=false --parameter='run_time:TIMESTAMP:2026-12-01 05:00:00'`.

## How changes play out

| Change | What the plan does |
| --- | --- |
| A new spec | Creates the backfill job (and the table), the scheduled query and the Masthead scan |
| A changed limit, sensitivity or severity | Updates the scheduled query, and a new backfill job rewrites the history with the new setting |
| A changed metric SQL or refresh setting | Updates the scheduled query and runs a new backfill (a `MERGE`, so safe to rerun) |
| A changed description, labels, severity, processing delay or `active` | Updates the Masthead scan in place, keeping its history |
| A changed `name`, `frequency` or `type` | Replaces the Masthead scan, losing its history and incidents. Visible as `-/+` |
| A renamed spec file | Re-creates the scan: the file name is its key |
| A removed spec | Destroys the scan and scheduled query. Its table stays, with its history; drop it yourself if you don't need it |

Invalid specs stop the plan with every problem listed.

## Dashboards

Masthead can export every scan's results to a BigQuery table in its shared dataset: the value, expected range and anomaly status of each rule and period, with the scan's labels. See the [`data_scans` table reference](https://docs.mastheadata.com/developer/api/data_scans) for the columns, a Looker Studio data source and suggested charts.

## Good to know

- **The backfill writes the newest periods too.** The scan is created with a row for every period it reads. BigQuery runs a new scheduled query right away and it recomputes the same last periods, so Terraform creates it only after the backfill has finished.
- **Backfill jobs are immutable.** A changed SQL creates a new job; old ones stay in BigQuery's job history, which is harmless.
- **Rerunning a backfill** without changing the spec, e.g. after the source data was corrected: `terraform apply -replace='module.scan["<spec file name>"].terraform_data.backfill_key'`. It rewrites the backfill window with a `MERGE`, so it's safe.
- **Learned ranges on small values.** Masthead's learned range is wide on series that average under 100, so express ratios per 10,000 rows rather than as percent or 0-1, or use fixed limits.
- **dbt instead of scheduled queries.** The SQL is plain `templatefile()` output, so the same specs could feed dbt models; Terraform would then manage only the backfill and the Masthead scans.
