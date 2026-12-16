---
trigger: always_on
description: Run visual snapshot tests before committing app changes, and stop to let the user inspect any snapshot diff instead of re-recording goldens silently.
---

# Snapshot Tests Before Committing

Because `untappd-v2` lands directly on `main` without PRs, visual snapshot tests must pass before committing any change under `Retappd/`, `RetappdNotificationService/`, `SnapshotTests/`, `project.yml`, or `Package.resolved`.

- **Run before committing:**
  ```bash
  ./scripts/snapshot-tests.sh --result-dir .build/snapshot-results
  ```
  A full iPhone + iPad pass records a tree stamp enforced by `.agents/hooks.json`. Commits touching only non-app paths (docs, `server/`, `.agents/`, `scripts/`, etc.) skip this requirement.
- **If a snapshot test fails or diffs:**
  1. **Stop** — do not commit, and do **not** run `scripts/snapshot-tests.sh --record` on your own.
  2. Tell the user which snapshot test(s) failed and export or point them to the visual diff attachments in `.build/snapshot-results/SnapshotTests-iPhone.xcresult` / `SnapshotTests-iPad.xcresult` (e.g. via `xcrun xcresulttool export attachments` or opening the `.xcresult`) so they can inspect the reference, failure, and diff images.
  3. Wait for the user to decide whether to fix the UI regression or approve re-recording goldens (`--record`), then re-run a full non-record pass to verify before committing.
