# Mimir

## Interesting points

This is pretty stock, but a few decisions:

* Tenanted, though so far using a single tenant; expecting to have external resources pushing at some point.
* Uses Mimir AlertManager for metrics-based alerting, not just Grafana. This is based on a comment from one of
  the Grafana devs on a bug stating that they would absolutely recommend this setup and only using Grafana
  alerting for combining multiple data sources or other fanciness that only it can do.
* Does not do its own scraping, expects to have metrics pushed to it from Alloy.
* Gets Rules pushed to it by Alloy; evaluates and sends alerts.
* Notifications go through a sidecar pod that accepts a webhook call and formats it to push to AppRise.

## Configuration

A wrapper around Grafana's `mimir-distributed` chart. Upstream values go under `mimir-distributed:`.

| Location | Role |
|----------|------|
| [`values.yaml`](values.yaml) | Static values, and `alertsToDrop` |
| [`values-tiles.yaml`](values-tiles.yaml) | Overrides for `tiles` (prod): S3 storage, resources |
| [`values-tiles-test.yaml`](values-tiles-test.yaml) | Resource requests/limits for `tiles-test` |
| [`application.helm.yaml`](application.helm.yaml) `valuesObject` | Cluster-templated keys only (gateway ingress, `extraObjects`, datasource org headers) |

Merge order: chart defaults, `values.yaml`, `values-<cluster_name>.yaml`, `valuesObject`. Helm replaces whole arrays, so keep `extraObjects` in one place.

The upstream chart can only switch all of its alerts on or off. [`templates/alerts.helm.yaml`](templates/alerts.helm.yaml) reads them from the installed chart version and leaves out the names in `alertsToDrop`; dashboards and recording rules come from the upstream chart directly.

[`webhook/`](webhook/README.md) is the source of the `alert-forward` sidecar image, not part of the chart.

* **Tenant Limits**: `ruler_max_rules_per_rule_group` is 100 in `values.yaml` (increased from default 20 for workload headroom).
