# che-container-mcp — Plugin Overview

Runs Linux container jobs through Apple's `container` CLI (tested with 1.7.1). The binary is downloaded by the wrapper from the GitHub release on first use.

## Components

- **MCP server** (`.mcp.json`, server id `container`) → `bin/che-container-mcp-wrapper.sh`, which installs `~/bin/CheContainerMCP` at the version `plugin.json` pins and then execs it. The wrapper is the one from che-ical-mcp with the names changed; its tests are `scripts/tests/plugin-wrapper-test.sh` in the source repo.
- **Skill** `container-jobs` — how to run a CI suite, wait on long jobs, and the failure modes.
- **Command** `/container-status` — service status and the job list.
- **Hook** `hooks/check-mcp.sh` (SessionStart) — one status line for the binary and one for the container service, plus, when the `container` CLI is installed, a line saying Linux container work uses `container_run`, not Docker Desktop. Read-only: it never downloads and never starts the service.
- **Hook** `hooks/docker-reminder.sh` (PreToolUse, matcher `Bash`) — when a command runs `docker run|build|exec|compose` or opens Docker Desktop, adds a reminder to use `container_run`. Reminds only, never blocks; silent when the `container` CLI is not installed. Tests: `scripts/tests/docker-reminder-hook-test.sh` in the source repo.

Python in a hook always runs as `python3 -I`: hooks run in the session's working directory, and isolated mode takes modules only from the Python installation (no working directory, `PYTHON*` variables or user site-packages).

## Versions

`plugin.json` `version`, `.claude-plugin/marketplace.json` (repo root) and `AppVersion.current` move together. A plugin version bump with no matching GitHub release makes the wrapper fall back to the latest release.

## Source

https://github.com/PsychQuant/che-container-mcp
