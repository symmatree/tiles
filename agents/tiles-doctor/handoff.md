# Handoff: tiles-doctor

For whoever is the tiles-doctor session next. Read it at the start; update it at the
end of a session, as a PR, not during.

The job, working patterns, traps and reading list are in
[docs/tiles-doctor.md](../../docs/tiles-doctor.md). Durable facts graduate there or
to the other docs; work graduates to issues. What stays here is what would otherwise
be dropped: open threads not yet worth an issue, and the state of things in progress.

## A win worth knowing

The prod cluster has run long enough for its one-year admin client certificate to
need renewing: issued 2026-01-07 02:28Z, expiring 2027-01-07 02:28Z. On 2026-12-08
the Talos provider's renewal window broke every Terraform plan (see the x509 trap in
the doc). Seth noted this is one of the first times a cluster has been kept alive
this long. It comes back about every 11 months.

## Punch list (2026-12-08)

- **#1042** (rotate the kubeconfig before the plan) is open. When it merges, its
  push-to-main `nodes-plan-apply` run is the first real run of the step: check that
  the "Rotate the cluster kubeconfig ahead of the plan" step applied
  `talos_cluster_kubeconfig.this` and the 1Password item on prod, the full plan then
  read the cluster normally, and the next scheduled plan is green. Delete the
  `tf-kubeconfig-rotate-first` branch after. The test cluster's VMs are stopped; it
  will hit the same window whenever it next runs.
- **coordinator#910** (Seth's campod mount notes) is open; once it merges, delete the
  remote `campod-mount-notes` branch (the local one is already gone).
- **CI tunnel follow-up, discussed with Seth, not built:** several WireGuard
  identities (slots such as `tunnel-${{ github.run_id % 4 }}`) so PR plans run in
  parallel, applies in their own concurrency group, `-lock=false` on PR plans. Seth's
  constraint: one terraform apply at a time, plans can run freely. Written up as a
  comment on #784.
- **#1003** (TLS "bad record MAC" at kube-apiserver-cubie-1 and two Cilium agents)
  and **#1004** (Cilium "Stale or unroutable IP" drops) are open and unworked since
  2026-12-04. #1003's "related to the CI no-route?" question is answered: no.

## State (2026-12-08)

- **Alloy positions persist** (#1006, `host-storage` preset, `/var/lib/alloy`).
  Verified across host-maintenance reboots: cp-1/wk-1 on 12-07 and wk-2/cp-2 on
  12-08 restarted their collectors with zero `loki_discarded_samples_total
  {reason="rate_limited"}`, where the same pairs dropped 38k and 48k before. The
  only burst since was the one-time ~273k at the 12-03 20:05Z rollout itself.
- **CI runs the tunnel in a namespace** (#1010). Every tunnel workflow has passed
  since; the probe that logged runner addresses is gone, so whether a run got a
  10.0.x runner is not recorded.
- **flight-analysis** runs on lancer in prod with a 6Gi request and 8Gi limit
  (#1019, merged) after it wedged wk-2 on 2026-12-06.
- **Argo CD Applications cascade-delete** (#1038, merged 2026-12-07).

## Carried from the 2026-11-08 handoff

Moved here from docs/tiles-doctor.md on 2026-12-08, not rechecked except where noted. Check each against the live system before acting.

- **Loki compaction**: failed every run from ~2026-11-06 14:50Z to 2026-11-08 on table `loki_index_20764` (2026-11-07) with `err=EOF`. Seth deleted the whole `loki_index_20764/` directory on raconteur on 11-08; the 22:53Z run then compacted all 279 tables with no failures, so 2026-11-07's logs are no longer queryable. Still logged every ~30 s afterwards: `index_set.go:308 table-name=loki_index_20764 msg="sync failed, retrying it" err=EOF`, from the index cache in loki-0's `/var/loki` emptyDir.
- **NodeSystemSaturation on tiles-cp-1**: firing since ~2026-11-07 20:20Z; 15-minute load per core 4.9 at 2026-11-08 14:12Z (cp-2 0.84, cp-3 0.58). Not looked at.
- **mapping-sim ODM pods**: `mapping-sim-process-{cztbj,ft8v4}-odm-*` OOMKilled and `mapping-sim-process-{dtbzt,w9x4j}-odm-*` Error, 12-17 h old. Not looked at.
- **Argo Workflows CRDs** are the minimal v4.1.6 variant (`argo-workflows-crds` 0.6.0), so #27625 applies to those kinds again. The `IncludeMutationWebhook=true` compare-option from #963 is still on fleet-control, host-maintenance and mapping-sim.
- **Memory sizing**: Seth's stated policy is request = 14-day p85 of working set rounded up to 8Mi, `GOMEMLIMIT` = request, limit = 14-day p95; for large Go processes, read the live heap from their own `/metrics`. Parked by Seth during the 11-07 recovery; only the request rule is written down (`charts/argocd-applications/values/grafana-tiles-values.yaml`).
- **Mimir ruler memory**: ~920 MiB working set at 2026-11-08 14:12Z against a 128 Mi request (was 126-143 MB daily max before the 2026-11-01 22:08Z rollout). Cause not established.
- **`MimirStrongConsistencyOffsetMissing`**: still firing. Caused by the ruler's internal evaluation (strong reads, no query-frontend, so no offsets). Seth agreed to drop it; the chart has no per-alert switch. Open choice: a `mimir-mixin` Tanka environment with `alertsToDrop` (and `mimirAlerts: false`), or an Alertmanager route to nothing.
- **mimir-kafka-0** is on a local-path PVC, so it can only run on tiles-wk-2 (still true 2026-12-06: it came back there after the wk-2 reboot).
- **tiles-wk-4** (nuc-g3p-2, 4 cores, 13000 MB, #962) joined 2026-11-07. The stopped tiles-test VMs (7411, 7421) are still declared in `tf/nodes/test.tfvars` on the same host; Seth says there is no tiles-test, and the docs still describe it as live.

Carried from 2026-11-06, not rechecked:

- **Mimir leftovers**: the NFS mount `mimir-shared-storage` and the `mimir-mimir-data` PV/PVC are unused since #928; 80 partial blocks from the outage should be deleted by the compactor after `compactor_partial_block_deletion_delay: 1d`. tiles-test Mimir still uses the filesystem backend.
- **versitygw**: why Container Manager failed the in-place build at 2026-11-01 18:40Z is unknown (Container Manager > Log on raconteur).
- **Grafana** to a `cluster-nfs` PVC (#766): deferred by Seth; needs `/var/lib/grafana` copied (the `grafana-mcp` service account exists only there).
- **lancer GPU** (#581): `amd.com/gpu: 1` advertised; no workload has used it yet.
- **cp-1's etcd secretbox key** was printed into a session transcript on 2026-10-29; rotating it is Seth's call.

Resolved since 2026-11-06: acebase is Ready; every Argo CD application is Synced and Healthy (postgres-operator included); `static-certs-sync-unifi` last succeeded 2026-11-08 07:30Z and `flight-analysis` 2026-11-08 04:00Z.

## Notes

- **Working with Seth, from the 2026-12 session.** He merges fast, often mid-turn:
  check PR state in the same turn as saying anything about it (that session once
  reported a merged PR as open). He wants the cluster usable, not post-mortem metrics about how
  it behaved while broken -- say what is wrong and what fixes it. Propose a design
  before building it; when he asked "does that work on a rebuild or cold start?", the
  honest answer (a targeted apply drags in the dependency chain) changed the design.
  Imperative changes to the cluster -- a reboot, a force-delete, a targeted apply --
  need his approval each time; ask once, with the exact action.
- **Peers.** Other sessions (flight-analysis, ...) send findings over cross-session
  messages. Their numbers were right; check against the primary source anyway, and
  reply to them with what you found and what you did not do.
- **Tools on Seth's workstation.** The kubernetes MCP server sometimes fails to
  connect; `kubectl` works. zsh globs `custom-columns=...[0]`, so quote it. The
  talos MCP returns huge dmesg output to a file; slice it with `jq -r '.lines[]'`.
