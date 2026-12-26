# che-container-mcp — Plugin Overview

Runs Linux container jobs through Apple's `container` CLI (tested with 1.7.1). The binary is downloaded by the wrapper from the GitHub release on first use.

## Components

- **MCP server** (`.mcp.json`, server id `container`) → `bin/che-container-mcp-wrapper.sh`, which installs `~/bin/CheContainerMCP` at the version `plugin.json` pins and then execs it. The wrapper is the one from che-ical-mcp with the names changed; its tests are `scripts/tests/plugin-wrapper-test.sh` in the source repo.
- **Skill** `container-jobs` — how to run a CI suite, wait on long jobs, and the failure modes.
- **Command** `/container-status` — service status and the job list.
- **Hook** `hooks/check-mcp.sh` (SessionStart) — one status line for the binary and one for the container service, plus, when the `container` CLI is installed, a line saying Linux container work uses `container_run`, not Docker Desktop. Read-only: it never downloads and never starts the service.
- **Hook** `hooks/docker-reminder.sh` (PreToolUse, matcher `Bash`) — when a command runs `docker run|build|exec|compose` or opens Docker Desktop (`open -a Docker`, `docker desktop start`, `osascript` whose script, from `-e` or standard input, starts the Docker application and does not only quit it), adds a reminder: `docker run` → `container_run`; build, exec and compose → the tools cannot do it, Apple's CLI has `container build` and `container exec` to consider first (compose has no equivalent), Docker needs the user's authorization; Docker Desktop → do not start it. A command that does several of these gets the advice for each. Reminds only, never blocks; the reminder reaches the model with the command's result, after the command has run. Silent when the `container` CLI is not installed. Only the `command` field counts: when bash finds that field and it has no "ocker", the hook ends in bash without starting Python (input with a JSON `\u` escape, without exactly one `command` key, or over 2 KiB goes to Python, which decides). Tests: `scripts/tests/docker-reminder-hook-test.sh` in the source repo.
- `hooks/container-cli.sh` — sourced by both hooks: finds the `container` CLI the way the server does (`container_path` in `$CHE_CONTAINER_MCP_HOME/config.json` or `~/Library/Application Support/che-container-mcp/config.json`, else `/usr/local/bin/container`), after `CHE_CONTAINER_CLI`, which only the hooks read (the server does not); accepts only a regular executable file. Each of the three paths counts only when it is absolute (starts with `/`) and has no line break. `CHE_CONTAINER_DEFAULT_CLI`, for the tests only, replaces the default `/usr/local/bin/container`, so a test never runs the real CLI.

Python in a hook always runs as `python3 -I`: hooks run in the session's working directory, and isolated mode takes modules only from the Python installation (no working directory, `PYTHON*` variables or user site-packages).

## Versions

`plugin.json` `version`, `.claude-plugin/marketplace.json` (repo root) and `AppVersion.current` move together. A plugin version bump with no matching GitHub release makes the wrapper fall back to the latest release.

## Source

https://github.com/PsychQuant/che-container-mcp
