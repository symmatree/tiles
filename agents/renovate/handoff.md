# Handoff: renovate

For whoever is the renovate session next. Read it at the start; update it at the end
of a session, as a PR, not during.

Durable facts about Renovate graduate to [docs/renovate.md](../../docs/renovate.md)
(and coordinator's `docs/renovate.md`); work graduates to issues. What stays here is
what would otherwise be dropped: open threads not yet worth an issue, and the state of
things in progress.

## Punch list

- **`facts/CLAUDE.md`** still calls `fables/CLAUDE.md` the canonical conduct doc and
  imports it (`@fables/CLAUDE.md`). Since fables#36 that file holds only fables
  specifics; conduct is `dotfiles-symm/agents/conduct.md`. facts is Seth's archivist
  repo; raise it, do not edit. Not raised yet.
- **Seed memories.** New roles get `memory/` copied by hand from
  `~/facts/claude-memories/<repo>/memory` -- a seed, not a shared or synced store.
  The tiles one is pruned to an empty index. `dotfiles-symm` (22) and `coordinator`
  (~89) are not pruned yet; several dotfiles-symm names look already covered by
  `conduct.md` (`peers-do-not-speak-for-seth`, `no-invented-critic`) -- unread, so
  unverified.
- **Renovate reports green when it aborts.** A repository-level abort
  (`result: lockfile-error`, `exitCode: 7` in the log) still ends the workflow
  `success`. Health check: `gh run view <id> --log | grep -o '"result": "[^"]*"'` --
  `done` is healthy. Mentioned to Seth 2026-12-08; no decision on failing the job.
- **Coverage gaps** with no issue: image tags in tiles chart values files; coordinator's
  `stacks/coordinator/mochi-mqtt.container` (`Image=docker.io/mochimqtt/server:2.7`;
  quadlets need an annotation plus regex). Talos, Kubernetes and the FC/ESC/radio
  firmware are out of scope by Seth's call (upgrade procedures); a way to check
  ArduPilot, AM32, ELRS and mLRS currency is wanted separately.

## State (2026-12-08)

- **tiles and coordinator** each run Renovate nightly from their own
  `.github/workflows/renovate.yaml`; every run since 2026-12-03 is `result: done`.
  Open: tiles#1037 (group), coordinator#908 (CLI); both green.
- **tiles managers:** github-actions, custom.regex, helmv3, argocd, dockerfile,
  pip_requirements, terraform (tiles#1001, #1013, #1023). The Jupyter base is taken
  Mondays only. JupyterHub runs `datascience-notebook-ssh:main` with `pullPolicy:
  Always`, so a new build lands at Seth's next server start, never under him.
- **coordinator managers:** dockerfile (+ `docker:pinDigests`), pip_requirements,
  npm, gomod, github-actions, pre-commit, custom.regex (coordinator#786). Its workflow
  installs Go and `hashin` for lock-file updates. `.github/actionlint.yaml` covers
  actionlint v1.7.12 not knowing `ubuntu-26.04` runners or app-token v3's `client-id`
  (coordinator#850).
- **unifi provider** is 0.70.1 in both tf roots (tiles#1028 removed, #1029 imported,
  #1030 dropped the spent blocks). `tf/bootstrap` is applied by hand; its 0.70.1 bump
  has not been planned there (it only reads `data "unifi_network"`).
- **VIO** is gone: coordinator#851 (images, builds), tiles#1034/#1036 (`vio-offline`
  env), coordinator#313 closed. Argo Applications now cascade-delete (Seth had another
  session do that).
- **Open issues:** tiles#1021 (jsonnet-bundler, Seth wants it evaluated separately),
  dotfiles-symm#128 (Renovate for dotfiles-symm), tiles#1035 (queued
  `nodes-plan-apply` runs cancelled; Seth prefers a real queue).
- **dotfiles-symm onboarding (#128), step 1:** dotfiles-symm#129 (workflow,
  github-actions + pre-commit + CLI pin, coordinator's actionlint config) and
  tiles#1041 (`ONEPASSWORD_SA_TOKEN`, hand-applied `tf/bootstrap`). Dry run: group
  (gitleaks, actionlint, CLI) plus 5 majors. After both land: trigger the first run,
  check `result: done`. Next steps agreed with Seth: the playbook's
  `golang_version`/`helm_version`; then pin the pip and brew tools that float today
  ("pinned and kept up to date is best of all"). Open question: whether the
  playbook's helm moves with tiles' CI helm. Left out: cubie-a7s Talos pins (follow
  the cluster), pi-image OS base URLs (no datasource).

## Notes

- **Required plan goes missing.** `nodes-plan-apply` shares one concurrency group, which
  keeps one pending run; when Renovate opens several PRs, earlier queued plans are
  cancelled (tiles#1035). Re-run them; a missing required check is never optional.
- **Rate limit.** `config:recommended` caps new PRs at 2 an hour (vulnerability PRs are
  exempt). After a config change that opens many PRs, the Dependency Dashboard's
  "Create all rate-limited PRs at once" box, plus a manual run, opens the rest.
- **Merging does not trigger Renovate**; it runs on the cron (7-12h late in practice)
  or `workflow_dispatch`. Ticking a dashboard box acts on the next run.
- **Debugging and dry runs.** docs/renovate.md has the read-only dry run against GitHub
  with `RENOVATE_BASE_BRANCH_PATTERNS` and `RENOVATE_USE_BASE_BRANCH_CONFIG=merge`. For
  a repo whose `main` has no config yet, that fails (`disabled-no-config`, then an
  empty config file name); pass the branch's config as JSON in `RENOVATE_CONFIG`
  instead (`npx -p json5 json5 renovate.json5`). Lock-file tools must be on PATH
  (Go, `hashin`) or the dry run shows `ENOENT` where CI would not.
- **The 2-hour rule** (Renovate `update/branch/index.js`): with artifact errors, a
  branch whose newest release is under 2h old aborts the whole run rather than
  opening the PR.
- **Grouping.** `group:allNonMajor` groups minor and patch only; coordinator adds a
  package rule for digest/pin updates. tiles gives the unifi provider its own PR.
- **Terraform.** Renovate rewrites `.terraform.lock.hcl` itself; it left tf/nodes'
  `constraints` line stale once (fixed by hand in #1029). A provider that renames a
  resource type cannot carry state with `moved` unless it implements `MoveState`;
  the unifi path was `removed` (old provider) then `import` (new), as two PRs, with
  each PR's CI plan as the check.
- **Building images locally.** buildah works in the notebook pod with
  `--root /var/tmp/... --storage-driver vfs` (the NFS home rejects xattrs). vfs copies
  every layer: the notebook image took ~330G. Delete it after.
- **GitHub quirks seen.** `Closes #N` in tiles#1023 did not close #720/#1020 on merge
  (closed by hand; cause unknown). Renovate-authored PRs re-run with a fresh merge ref
  by close and reopen; pushing to a Renovate branch stops Renovate updating it.
- **Working with Seth.** He merges fast, often mid-turn: query PR state before saying
  anything about it. Build and push the requested change first; watch runs in the
  background, never as a foreground wait that blocks him. When he redirects, still
  read what already ran. For infra changes, the real pipeline's plan usually beats a
  hand-built sandbox, but that is a judgment call, not a rule. GitHub settings are
  Terraform in `tf/bootstrap`, which he applies by hand.
- **Session layout.** Role CLAUDE.md imports load at start; a non-home checkout's
  CLAUDE.md loads only once a file in it is read.
