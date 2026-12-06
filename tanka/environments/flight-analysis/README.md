# flight-analysis: the per-flight notebook workflow

An Argo WorkflowTemplate, `flight-analysis`, that runs coordinator's flight-analysis runner,
[`analysis/runner.py`](https://github.com/symmatree/coordinator/blob/main/analysis/runner.py), against
the flights on the raconteur NAS: every flight nightly, from a CronWorkflow, or one flight on demand
through its `flight` parameter. What a run does, what it writes and when it skips a product is
coordinator [`docs/flight-analysis-runner.md`](https://github.com/symmatree/coordinator/blob/main/docs/flight-analysis-runner.md);
which notebooks make up the set is coordinator `analysis/README.md`. This page is the cluster side.

**Schedule:** `0 4 * * *` (04:00 UTC daily), the CronWorkflow `flight-analysis`. Every run of the
template, nightly or on demand, takes the mutex `flight-analysis`, so runs queue rather than write
the same files at once.

## Architecture

| Component | Detail |
|-----------|--------|
| Image | [`containers/datascience-notebook-ssh/`](../../../containers/datascience-notebook-ssh/) -- papermill, playwright/Chromium, LaTeX, folium, zstd |
| Runner and notebooks | Public `coordinator` repo, `main`, cloned fresh each run into an emptyDir (`/workspace/coordinator`); the container runs `analysis/runner.py` from that checkout. |
| NFS mount | `raconteur.ad.local.symmatree.com:/volume2/datasets/flights` at `/mnt/flights` (ReadWriteMany, Retain PV) |
| Namespace | `flight-analysis` |
| Resources | Prod: request 500m CPU / 6Gi RAM, limit 8Gi RAM, on `lancer` (toleration for its `dedicated=heavy` taint plus a nodeSelector, as the jupyterhub singleuser and odm). Test: request 500m / 1Gi, limit 4Gi, no placement |

PDF generation uses `jupyter nbconvert --to webpdf` (Playwright/Chromium headless). The `PLAYWRIGHT_BROWSERS_PATH` env var is baked into the image at `/opt/playwright-browsers`.

## Operator notes

**One flight, now** (`<platform>/<flight>` under the share's `flights/`):
```bash
argo submit -n flight-analysis --from workflowtemplate/flight-analysis -p flight=rekon10/<flight> --watch
argo logs -n flight-analysis @latest -f
```

**Every flight, now:** the same without `-p flight`.

What a run will skip, and how to force a product to rerun, is coordinator `docs/flight-analysis-runner.md`, "Freshness".

## Files

- [`main.jsonnet`](main.jsonnet) -- PV, PVC, ServiceAccount and Role, WorkflowTemplate, CronWorkflow
- [`application.yaml`](application.yaml) -- Argo CD Application (umbrella chart pointer)
- [`spec.json`](spec.json) -- Tanka environment spec

## Dependencies

- raconteur NAS reachable from the cluster on NFS (static PV -- no dynamic provisioner involved)
- [`github.com/symmatree/coordinator`](https://github.com/symmatree/coordinator) public (cloned at runtime, no credentials needed)
- [`containers/datascience-notebook-ssh/`](../../../containers/datascience-notebook-ssh/) image built and pushed to GHCR
