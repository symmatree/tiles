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

## Punch list (2026-12-22)

- **Control plane onto the Cubies (#886).** Now: tiles-cp-1 (the last VM), cubie-1,
  montana; etcd has those three members. Images for marino (.15), montana (.16) and
  elway (.14, cubie-1's replacement) are on datasets `cubie-a7s/` and listed on #886.
  - **marino** never got a link: no green link LED, nothing answers ARP at 10.0.128.15
    after a power cycle, another switch port, another charger port and a reseated
    card. Seth has pulled it to reflash and try other power/network.
  - **Next, in order:** marino joins (`metal_arm_nodes`, `type = "control"`, merge only
    once it answers `talosctl version --insecure`); cubie-1 leaves (check how the
    talos-metal reset on destroy treats etcd first) and its card is reflashed with
    elway; tiles-cp-1 leaves.
  - **Removing a control-plane VM** (cp-3 #975, cp-2 #1076/#1077): `talosctl -n <ip> etcd
    leave` before the merge (talos-vm has no reset on destroy); remove the node from
    host-maintenance `main.jsonnet` + README, `taint-vms.yaml` and the etcd check in
    `docs/talos.md` in the same PR; after the apply, `kubectl delete node`. Check what
    ran on it (`kube_pod_info{node=...}`) rather than assuming the taint kept it empty.
  - **Resize tiles-wk-2** into cp-2's space on nuc-g2p-2 (4 cores, 11.4 GB host):
    3 -> 4 cores, 6000 -> 9000 MB. Agreed with Seth, not built. The VMs have no
    hotplug, so it needs a restart: drain wk-2 first (ask), and mimir-kafka-0 is pinned
    there by local-path. Confirm in the plan whether the bpg provider reboots the VM.
  - Cubie supply voltage is not readable: the AXP318W has ADCs, but no driver reads
    them (the out-of-tree series DockSeed backports covers regulators and interrupts
    only) and our device tree has only its `regulators` node.
  - `~/.talos/tiles.yaml` from 1Password (refreshed 2026-12-24) has endpoints .11, .14
    (elway, not up yet) and .16, and no default nodes: pass `-n`.
- **Memory sizing, first pass.** Ruler working set over 18 h after the ballast came
  off (to 2026-12-11 ~17:00Z): p85 108 MiB, p95 114 MiB, max 127 MiB, against a 128Mi
  request. Not put to Seth. JupyterHub proxy (CHP, peak 119 MiB) memory request so it
  is not BestEffort: agreed 2026-12-10, not built.
- **Descheduler** (LowNodeUtilization, `nodeFit`, one eviction per run): discussed
  2026-12-10, agent-proposed, to follow honest requests. Not filed.
- **raconteur.** Disk 1 replaced and md2 rebuilt (NodeRAIDDegraded cleared by
  2026-12-16). Alert gap not filed (offered twice): `diskHealthStatus` stayed Normal
  through weeks of remapping, `diskBadSector` wraps at 65,536, nothing alerts on
  `diskStatus != 1`. Pool 1's read-write RAID1 M.2 cache (970 EVO Plus, 85% / 89%
  used, spare 100%, 0 media errors) is Seth's call.
- **#1059** (ingester flush on shutdown): verified on a graceful pod delete
  2026-12-16 21:40Z; still to see on a host-maintenance drain.
- **JupyterHub.** #1069: hub JupyterHub 5.5.5 (newest stable z2jh 4.5.0) vs
  jupyterhub-singleuser 6.2.0 in the notebook image. Not filed (offered): KubeSpawner's
  pod reflector died in the 2026-12-16 API outage and nothing restarts it; the hub then
  marks running servers stopped and spawns time out. A hub restart fixed it.
- **CI tunnel slots** (one apply at a time, plans free): comment on #784, not built.
- **#1003 / #1004** open. cubie-1 logs `local error: tls: bad record MAC` on etcd peer
  streams, including minutes before each of its three abrupt reboots (11-26, 12-02,
  12-18); it is being replaced by elway in any case.
- `ci-tools/crd-charts/sources.yaml` is outside Renovate, so controller CRDs lag their
  charts (cert-manager in #1073). Seth: not worried, pick it up some time.

## State (2026-12-22)

- **Mimir:** ruler ballast off (#1045); ingesters flush on shutdown (#1058) after an
  ingester move lost ~2 h of partition 1 on 2026-12-15; memberlist `rejoin_interval:
  5m` (#1072) after the distributor and query-frontend split into their own gossip
  cluster from 2026-12-17 to 12-20. Store-gateway index headers are on an emptyDir, so
  after a restart an all-time query (no time range) times out rebuilding them; ranged
  queries are fine.
- **2026-12-16 ~20:27-20:45Z:** both VMs on nuc-g2p-2 became unreachable; etcd lost
  its leader ~100 times (cp-2 the slow peer), the API stalled, ingester-0 wedged until
  deleted. Trigger not established; the host exporter collects no network metrics.
  cp-2 has since been removed.
- **Upgrades applied:** Argo CD chart 10.20.12 (#1068, client QPS/burst moved to
  `configs.params`); Cilium 1.20.6, cert-manager v1.22.0 and its CRDs (#1070, #1073).
- **GitHub:** 2026-12-18 GitHub-side failures (503s, refused connections) hit Argo's
  repo-server too; 2026-12-21 `publish-crd-charts` failed twice tagging on ghcr, then
  passed on the third attempt.
- Earlier, still true as far as checked: tiles-test retired in practice; a push to
  main applies prod (docs corrected); Alloy positions persist (#1006); CI tunnel in a
  namespace (#1010); Argo CD Applications cascade-delete (#1038).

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
- **From the 2026-12 sessions (also in local memory, which does not move machines).**
  Merged Renovate bumps are approved upgrades: make them apply without asking. Report
  what a measurement rules out; do not rank causes by likelihood, least of all Seth's
  own steps. No cautions about quorum or redundancy he already knows. Long waits go in
  the background; never sit in a foreground wait while he is talking. Ask before an
  imperative step taken from a passing remark (re-running a workflow counts).
- **Workstation rebuilt 2026-12-24** (WSL, Ubuntu 26.04): dotfiles-symm#151 fixed the
  cold start. Notebook Python packages are in `~/.venv`, not the system Python.
- **Tools on Seth's workstation.** The kubernetes MCP server sometimes fails to
  connect; `kubectl` works. zsh globs `custom-columns=...[0]`, so quote it. The
  talos MCP returns huge dmesg output to a file; slice it with `jq -r '.lines[]'`.
