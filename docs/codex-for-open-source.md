# Codex for Open Source Notes

## One-Sentence Project Summary

Codex Desktop Companion is an extended fork of `Zaki362/codex-widget` that turns a local macOS Codex quota widget into a small desktop companion with quota visibility and a red/yellow/green Codex Work Status Light.

## Why This Project Fits

This project is a practical open-source companion for people using Codex on macOS. It is small enough for contributors to understand, but it touches real product concerns: native macOS UI, WidgetKit, local log parsing, privacy boundaries, deterministic status modeling, installer ergonomics, and end-to-end desktop testing.

It is also a good fit for Codex-assisted open-source work because future tasks can be split into focused issues:

- improve the local installation flow;
- harden the status reducer with fixtures and edge cases;
- document privacy behavior clearly;
- add release packaging;
- test real Codex hook behavior on a Mac;
- review and merge appropriate upstream changes.

The project does not need inflated claims to be useful. Its value is in making a daily Codex workflow more visible and less interruptive.

## Current Maintainer Contributions

This checkout is configured as a user-maintained fork:

```text
origin   https://github.com/linchuan12138/codex-widget.git
upstream https://github.com/Zaki362/codex-widget.git
```

The local fork history includes work such as:

- adding the Codex Work Status Light;
- adding the Python status engine and status command scripts;
- integrating the status light into the Swift menu bar app;
- documenting the status architecture;
- adding reducer tests for idle, working, waiting, approvals, tool outputs, terminal events, stale activity, and multi-task priority;
- improving quota display and refresh behavior.

These contributions extend the upstream quota widget rather than replacing its original authorship.

## Relationship To Upstream

The upstream project is `Zaki362/codex-widget`. This fork should keep that attribution visible in the README, release notes, and application text.

During the packaging pass on 2026-08-13, local git metadata showed the current branch ahead of `upstream/main` by 2 commits and behind by 11 commits before these documentation changes were committed. That means future maintenance should include a careful upstream review before merging or rebasing. The fork should not claim that upstream work, existing app structure, or the original quota widget idea was created from scratch here.

## What I Would Use Codex For Next

Good Codex-assisted follow-up work includes:

- turning the roadmap into small GitHub issues with acceptance criteria;
- comparing upstream changes and preparing a clean sync plan;
- creating a first GitHub release checklist;
- improving installer diagnostics without requiring users to understand Xcode internals;
- adding more status engine fixtures for real rollout edge cases;
- writing a contribution guide that helps contributors avoid touching private Codex credentials;
- adding a lightweight privacy page and security reporting process.

## Short Application Text

Codex Desktop Companion is my maintained extended fork of `Zaki362/codex-widget`. The upstream project provides a native macOS Codex quota widget. My fork keeps that attribution and extends the project into a desktop companion for daily Codex use, with local quota visibility plus a Codex Work Status Light: a red/yellow/green floating indicator that shows whether Codex is idle, working, or waiting for user input.

My current contributions focus on the companion layer: a deterministic Python status reducer, status command scripts, Swift menu bar integration for the floating light, status architecture documentation, and reducer tests for approvals, pending tools, terminal events, stale activity, and multi-task priority. The project stays local-first: it parses local Codex rollout logs, does not read `~/.codex/auth.json`, and does not use a hosted backend.

I want to use Codex for Open Source to turn this fork into a cleaner public project: create issue-sized roadmap tasks, review upstream changes honestly, improve installation and release packaging, expand status light test coverage, and document privacy and contribution boundaries clearly.

## Risks And Honest Boundaries

- This is an extended fork, not an original project built from scratch.
- The upstream author and project should remain credited.
- The current installation flow is still source-based and expects a local Xcode setup.
- The status light is deterministic but depends on local Codex rollout and hook behavior, so it still needs real-world Mac validation across more workflows.
- No claims should be made about user count, adoption, stars, production deployments, or official OpenAI endorsement unless those facts are separately verified.
- The project parses local Codex logs, so privacy documentation and conservative defaults matter.
