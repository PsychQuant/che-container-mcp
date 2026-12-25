# Changelog

## [Unreleased]

### Added

- Plugin PreToolUse hook (`hooks/docker-reminder.sh`, matcher `Bash`): a command that runs `docker run`, `docker build`, `docker exec`, `docker compose` or opens Docker Desktop (`open -a Docker`, `open -b com.docker.docker`, `docker desktop start`, `osascript` whose script starts the Docker application and does not only quit it) gets a reminder: `docker run` points to `container_run`; build, exec and compose say the tools cannot do them, name `container build` and `container exec` of Apple's CLI to consider first, and say that Docker needs the user's authorization; Docker Desktop is not to be started. A command that does several of these gets the advice for each. It only reminds, never blocks, reaches the model after the command has run, and stays silent when the `container` CLI is not installed. Only the command itself counts: when bash finds the `command` field and it has no "ocker", Python is not started (a JSON `\u` escape, a missing or repeated `command` key, or input over 64 KiB leaves the decision to Python). The Python in the plugin's hooks runs isolated from the working directory (`python3 -I`) (#1).
- SessionStart status line says Linux container work uses `container_run`, not Docker Desktop, when the `container` CLI is installed; `container-jobs` skill gains trigger words (a documented `docker run`, CI parity, `swift:6.0.3-noble`) and a `docker run` → `container_run` translation table (#1).
- Both plugin hooks use the `container` CLI the server uses: `container_path` from the config file, else `/usr/local/bin/container`. `CHE_CONTAINER_CLI`, read only by the hooks, comes first and must name a regular executable file; it, `CHE_CONTAINER_MCP_HOME` and `container_path` count only as absolute paths without a line break (#1).

## [0.1.0] - 2026-11-20

### Added

- Seven tools wrapping Apple's `container` CLI (tested with 1.7.1): `container_status`, `container_image_ensure`, `container_run`, `container_job_status`, `container_job_wait`, `container_job_result`, `container_job_cancel`.
- Detached jobs with a `/bin/sh` wrapper that records the exit code to a job-owned mount, with a log marker as fallback.
- Job records on disk, reconciled on startup and on every query, so jobs survive a server restart.
- Logs copied to the host before a job's container is deleted.
- Mount validation (read-only source, writable output, `realpath`, no nesting, no `/` or home, no commas).
- Idle-sleep assertion while jobs run, sleep/wake recording and `host_slept_during_job`.
- Docker only with a single-call `allow_docker: true` while `container` is unavailable.
- `--cli` mode, universal Developer ID build script and `.mcpb` manifest.
