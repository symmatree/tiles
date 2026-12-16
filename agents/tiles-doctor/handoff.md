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

## Punch list (2026-12-11, draft -- updated through the session)

- **Memory sizing, first pass.** Ruler working set over the 18 h after the ballast
  came off (to 2026-12-11 ~17:00Z): p85 108 MiB, p95 114 MiB, max 127 MiB, against
  a 128Mi request. Under Seth's rule (below) that is request 112Mi; a p95 limit of
  ~114Mi would sit under the observed max. Not yet put to Seth. Also give the
  JupyterHub proxy (CHP, peak 119 MiB) a memory request so it is not BestEffort --
  agreed with Seth 2026-12-10, not built.
- **Descheduler** (kubernetes-sigs/descheduler, LowNodeUtilization, `nodeFit`, one
  eviction per run) discussed with Seth 2026-12-10 as the "move one pod that would
  land elsewhere" tool; agent-proposed, to follow honest requests. Not filed. Seth's
  capacity direction: cubies become the control plane, the NUCs become pure workers,
  the Ryzen joins later as a dedicated (tainted) node.
- **raconteur alert gap, not filed (offered twice, no answer yet).** Disk 1 remapped
  sectors from September to failure with `diskHealthStatus` at 1 (Normal) throughout;
  `diskBadSector` appears to wrap at 65,536; nothing alerts on `diskStatus != 1` or
  on sector growth. Details in the facts KB `Synology/Raconteur.md` (facts PR #24).
- **raconteur Disk 1 replacement**: renewed HGST He10 10TB ordered 2026-12-11.
  Storage Pool 1 (md2, RAID10, Disks 1-4) is degraded until the repair finishes.
  Pool 1's read-write RAID1 M.2 cache (970 EVO Plus, 85% / 89% used, spare 100%,
  0 media errors) is Seth's call: replace, ride down, or switch to read-only. Swap
  it only after the rebuild.
- **CI tunnel follow-up, discussed with Seth, not built:** several WireGuard
  identities (slots such as `tunnel-${{ github.run_id % 4 }}`) so PR plans run in
  parallel, applies in their own concurrency group, `-lock=false` on PR plans. Seth's
  constraint: one terraform apply at a time, plans can run freely. Written up as a
  comment on #784.
- **Mimir ingester restarts lose the unshipped head (observed 2026-12-15).** #766 put
  the ingester TSDB on `emptyDir`, with a values comment that "with ingest storage an
  ingester replays from Kafka on restart". It does not: mimir-ingester-1 came back at
  06:11Z on another node (wk-4) with an empty WAL, resumed from its committed offset
  (`last_consumed_offset=41794609`) and reported itself caught up, so partition 1's
  head since its 05:06Z block upload (~04:00-06:10Z) is gone, although Kafka still
  holds it. Data already shipped (to ~04:00Z) is invisible for 12 h
  (`query_store_after`) and then returns. The cost is about 2 h of half the tenant's
  series each time an ingester pod moves. Seth chose flush-on-shutdown and accepted
  crash loss: #1058 (`flush_blocks_on_shutdown: true`, grace 300 s) merged 2026-12-15
  18:56Z; both ingesters ran it by 19:51Z (the rollout itself lost each head, accepted).
  Tracked in #1059: after the next host-maintenance move, confirm no gap and an upload
  at shutdown. Reported by mapping. 01:00-04:00Z on 12-15 returned once past 12 h;
  04:00-06:10Z is lost, as predicted.
- **2026-12-16 ~20:27-20:45Z: VMs on nuc-g2p-2 unreachable; etcd and Mimir fell over.**
  etcd peers saw 3.5-4.5 s round trips and peer i/o timeouts to tiles-cp-2 (term 648 ->
  748); its etcd health check failed ~20:31Z and recovered ~20:45Z, no reboot. The
  API stalled: the hub's KubeSpawner could not list pods at 20:31:18Z and marked
  Seth's running server stopped (it was later replaced when he restarted it);
  controller-managers on cp-1/cp-2 and the cp-2 scheduler restarted at 20:43Z.
  At 20:29Z mimir-ingester-0 (wk-4) got i/o timeouts to every wk-2 pod (Kafka,
  ingester-1, ruler), stopped heartbeating to the ring at 20:27:52Z and stayed wedged
  ("partition 0: too many unhealthy instances in the ring") until deleted at 21:40Z
  with Seth's approval. cp-2 and wk-2 share nuc-g2p-2; its host exporter shows no
  IO, memory or disk-write spike and collects no network metrics, so the trigger is
  not established. cp-2 chronic: 1 vCPU, CPU PSI some ~27-30%, IO full ~8.5% of
  uptime. Seth plans to move the control plane to the cubies (maybe the weekend of
  2026-12-19).
- **#1003** (TLS "bad record MAC" at kube-apiserver-cubie-1 and two Cilium agents)
  and **#1004** (Cilium "Stale or unroutable IP" drops) are open and unworked since
  2026-12-04.

## State (2026-12-11)

- **tiles-wk-1 wedge, 2026-12-10 ~12:15-13:55Z.** mimir-ruler at 1.3 GiB (128Mi
  request) on the 3.9 GiB node: memory PSI full ~34%, IO PSI ~99%, load 35. The
  BestEffort JupyterHub proxy was killed repeatedly (502s on notebook.), and the
  ruler, mimir-gateway and node-exporter on wk-1 degraded with it, so alerting and
  Mimir queries were impaired. Deleting the ruler pod (Seth approved) recovered the
  node in ~2 min.
- **Ruler ballast off** (#1045, merged 2026-12-10 17:17Z, deployed by 17:21Z).
  mimir-distributed 6.2.x (Renovate, 6.0.5 -> 6.2.2, 2026-10-30) added a 1 GiB
  `-mem-ballast-size-bytes` to the ruler, and it was resident. Heap went from ~45 MB
  to 1.2 GB; after the fix heap 45 MB, RSS 141 MB, 501 rules in 92 groups.
- **#1042 merged 2026-12-08**; every `nodes-plan-apply` run since is green,
  including the scheduled plans on 12-09 and 12-11. coordinator#910 merged; both
  branches are gone.
- **tiles-test is retired in practice** (Seth, 2026-12-10): one node can no longer
  model the cluster. A push to main applies prod; `docs/environment-strategy.md` was
  corrected in this PR.
- Earlier state, still true as far as checked: Alloy positions persist (#1006); CI
  runs the tunnel in a namespace (#1010); flight-analysis on lancer with 6Gi/8Gi
  (#1019); Argo CD Applications cascade-delete (#1038).

## Carried from the 2026-11-08 handoff

Moved here from docs/tiles-doctor.md on 2026-12-08, not rechecked except where noted. Check each against the live system before acting.

- **Loki compaction**: failed every run from ~2026-11-06 14:50Z to 2026-11-08 on table `loki_index_20764` (2026-11-07) with `err=EOF`. Seth deleted the whole `loki_index_20764/` directory on raconteur on 11-08; the 22:53Z run then compacted all 279 tables with no failures, so 2026-11-07's logs are no longer queryable. Still logged every ~30 s afterwards: `index_set.go:308 table-name=loki_index_20764 msg="sync failed, retrying it" err=EOF`, from the index cache in loki-0's `/var/loki` emptyDir.
- **NodeSystemSaturation on tiles-cp-1**: firing since ~2026-11-07 20:20Z; 15-minute load per core 4.9 at 2026-11-08 14:12Z (cp-2 0.84, cp-3 0.58). Not looked at.
- **mapping-sim ODM pods**: `mapping-sim-process-{cztbj,ft8v4}-odm-*` OOMKilled and `mapping-sim-process-{dtbzt,w9x4j}-odm-*` Error, 12-17 h old. Not looked at.
- **Argo Workflows CRDs** are the minimal v4.1.6 variant (`argo-workflows-crds` 0.6.0), so #27625 applies to those kinds again. The `IncludeMutationWebhook=true` compare-option from #963 is still on fleet-control, host-maintenance and mapping-sim.
- **Memory sizing**: Seth's stated policy is request = 14-day p85 of working set rounded up to 8Mi, `GOMEMLIMIT` = request, limit = 14-day p95; for large Go processes, read the live heap from their own `/metrics`. Parked by Seth during the 11-07 recovery; only the request rule is written down (`charts/argocd-applications/values/grafana-tiles-values.yaml`).
- **Mimir ruler memory**: resolved 2026-12-10, the chart ballast (#1045); see State.
- **`MimirStrongConsistencyOffsetMissing`**: still firing. Caused by the ruler's internal evaluation (strong reads, no query-frontend, so no offsets). Seth agreed to drop it; the chart has no per-alert switch. Open choice: a `mimir-mixin` Tanka environment with `alertsToDrop` (and `mimirAlerts: false`), or an Alertmanager route to nothing.
- **mimir-kafka-0** is on a local-path PVC, so it can only run on tiles-wk-2 (still true 2026-12-06: it came back there after the wk-2 reboot).
- **tiles-wk-4** (nuc-g3p-2, 4 cores, 13000 MB, #962) joined 2026-11-07. The stopped tiles-test VMs (7411, 7421) are still declared in `tf/nodes/test.tfvars` on the same host; Seth says there is no tiles-test, and the docs still describe it as live.

Carried from 2026-11-06, not rechecked:

- **Mimir leftovers**: the NFS mount `mimir-shared-storage` and the `mimir-mimir-data` PV/PVC are unused since #928 (the ruler pod still mounts the PVC, as volume `mimir-shared-storage`, on 2026-12-10); 80 partial blocks from the outage should be deleted by the compactor after `compactor_partial_block_deletion_delay: 1d`. tiles-test Mimir still uses the filesystem backend.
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
