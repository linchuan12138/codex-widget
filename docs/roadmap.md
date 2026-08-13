# Roadmap

This roadmap is intentionally issue-sized. Each item should be small enough to become a GitHub issue with acceptance criteria.

## 1. Prepare The First GitHub Release

Package the current fork as a clear public release.

Acceptance criteria:

- Add a release checklist for build, signing, smoke testing, and notes.
- Tag a version only after local tests and a manual app launch check pass.
- Release notes include fork attribution and status light scope.

## 2. Improve Local Installation Diagnostics

Make `scripts/install-local.command` easier to debug when Xcode, signing, or WidgetKit registration fails.

Acceptance criteria:

- Print concise environment checks before building.
- Show the selected Xcode path and target install path.
- Provide next-step hints for common failures without deleting user files.

## 3. Expand Status Light Fixture Tests

Add more reducer fixtures based on realistic Codex rollout patterns.

Acceptance criteria:

- Cover overlapping turns in the same session.
- Cover stale hook-only starts.
- Cover approval requests that are resolved by matching outputs.
- Cover auto-review permissions staying yellow.

## 4. Manual End-To-End Status Light Test Plan

Document how to validate the floating light against real Codex sessions on macOS.

Acceptance criteria:

- Include green, yellow, and red scenarios.
- Include Codex hook trust setup.
- Include multi-session behavior.
- Include rollback steps for removing hooks.

## 5. Privacy Documentation Pass

Create a short privacy page that explains exactly what local files are read and written.

Acceptance criteria:

- List quota input files and generated snapshot files.
- List status light input files and generated status files.
- Explicitly state that `~/.codex/auth.json` is not read.
- Explain what users should review before sharing logs or snapshots.

## 6. Contribution Guide Polish

Make it easier for outside contributors to send safe, scoped pull requests.

Acceptance criteria:

- Document test commands.
- Document privacy-sensitive paths contributors should avoid collecting.
- Document expected fork attribution.
- Add a short issue template later if the repository starts receiving outside reports.

## 7. Upstream Sync Review

Compare this fork against `upstream/main` and decide which upstream changes should be merged.

Acceptance criteria:

- Summarize upstream commits since the fork point.
- Identify conflicts or behavior changes before merging.
- Preserve status light changes during any merge or rebase.
- Update attribution and changelog notes after sync.

## 8. Optional Phone Status Sync Experiment

Explore whether the status light state can be mirrored to a phone without weakening the local-first privacy model.

Acceptance criteria:

- Start with a design note, not implementation.
- Compare local network, iCloud, Shortcuts, and no-sync options.
- Document privacy tradeoffs.
- Do not add a remote service by default.

## 9. Widget Refresh Reliability Checks

Create a repeatable test plan for WidgetKit refresh behavior after Codex has been idle for a while.

Acceptance criteria:

- Include fresh install, app relaunch, idle session, and active Codex session cases.
- Record expected refresh windows.
- Document known WidgetKit scheduling limitations.

## 10. Lightweight Project Screenshots

Add public README screenshots once the current UI is manually verified.

Acceptance criteria:

- Show the quota widget and status light clearly.
- Avoid exposing local usernames, project names, tokens, or account details.
- Include dark mode or light mode only after checking the UI is current.
