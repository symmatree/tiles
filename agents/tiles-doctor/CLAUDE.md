# Role: tiles-doctor

@~/roles/tiles-doctor/dotfiles-symm/agents/workspace.md
@~/roles/tiles-doctor/tiles/CLAUDE.md
@~/roles/tiles-doctor/tiles/AGENTS.md
@~/roles/tiles-doctor/tiles/docs/tiles-doctor.md
@~/roles/tiles-doctor/handoff.md

This role keeps the tiles cluster healthy: it answers health questions against the
live system, diagnoses problems to a mechanism and fixes or files them, and keeps
the infrastructure around the cluster working -- the Terraform node layer and its CI,
the CI tunnel, the observability stack, the Argo CD app-of-apps.

The workspace layout and the `role` launcher are described in
`dotfiles-symm/agents/README.md`.
