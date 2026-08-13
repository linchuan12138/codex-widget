# Security Policy

## Reporting A Vulnerability

Please report security or privacy issues privately to the maintainer before opening a public issue. If the repository does not list a preferred private contact yet, open a minimal public issue that says a private report is available, but do not include secrets, account data, or raw Codex logs.

## Sensitive Local Data

This project is designed to stay local-first. It should not read or collect:

```text
~/.codex/auth.json
```

The app and scripts may read local Codex rollout logs to derive quota and status information:

```text
~/.codex/sessions/**
~/.codex/archived_sessions/*.jsonl
```

They may write derived local state:

```text
~/Library/Containers/com.guohuaz.CodexQuota.Widget/Data/Library/Application Support/CodexQuota/quota-snapshot.json
~/.codex-status/state.json
~/.codex-status/observations.jsonl
```

Do not attach raw copies of these files to public issues. If a report requires examples, provide a reduced synthetic fixture.

## Scope

Security-sensitive areas include:

- local Codex log parsing;
- generated quota snapshots;
- status hook handling;
- installation scripts;
- any future sync or sharing feature.

Features that would send data off-device should be discussed explicitly before implementation and should not be enabled by default.
