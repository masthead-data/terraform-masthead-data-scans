# Scan specs

One YAML file per data scan: a metric SQL query, its schedule and its series. Every `*.yaml` here becomes a scan table in `masthead_dq`, a BigQuery scheduled query and a Masthead data scan. Empty by default.

See [examples/](../examples/) for the format, one example per kind of scan, and the spec reference in the [README](../README.md#spec-reference).
