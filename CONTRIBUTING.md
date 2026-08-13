# Contributing

Thanks for considering a contribution. This repository is a maintained extended fork of `Zaki362/codex-widget`, so please preserve upstream attribution in docs, release notes, and larger code changes.

## Good First Areas

- Installation diagnostics and documentation.
- Status light reducer tests.
- Widget refresh reliability checks.
- Privacy and security documentation.
- Small macOS UI fixes that match the existing SwiftUI style.

## Local Checks

Run the checks that match the files you changed:

```sh
python3 -m unittest discover -s Tests/StatusEngineTests -p 'test_*.py'
swift run CodexQuotaCoreChecks
```

The app and widget still need manual macOS validation for install, launch, WidgetKit registration, and real Codex hook behavior.

## Privacy Boundaries

Do not commit or request private local files such as:

```text
~/.codex/auth.json
~/.codex/sessions/**
~/.codex/archived_sessions/*.jsonl
~/.codex-status/**
```

If a bug needs a log fixture, reduce it to a minimal synthetic example with account data, local paths, and project names removed.

## Pull Request Notes

- Keep changes focused and explain the user-visible behavior.
- Add or update tests for reducer behavior and parsing logic.
- Mention any manual macOS checks you ran.
- Call out any upstream behavior you changed or intentionally preserved.
