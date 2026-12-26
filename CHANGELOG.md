# Changelog

## [Unreleased]

## [0.3.0] - 2026-12-27

### Changed

- **The Mac may sleep while a job runs.** Its user decides that, not this server (#18). To keep it awake for jobs as before, set `"keep_awake": true` in `config.json`.
- `host_slept_during_job` comes from the system's own count of the time asleep. It no longer needs a server that watches, so it is `"unknown"` less often.
- `container_job_result` has `host_slept_seconds` instead of `sleep_events`.
- Without a server that watches, `ended_at` of a job that left no exit code is the time somebody first asked (`ended_at_source` is `observed`, as before).
- Sessions that still run 0.2.0 keep the Mac awake for running jobs until they are opened again.

### Fixed

- An idle server used 0.4 % of a processor core, for each open client session. Every 15 seconds it read all job records two times (#18).
- `started_at` and `elapsed_seconds` count from the start of the container, also for a job that nobody asked about while it ran.
- With `keep_awake`, a job from before the Mac was started again, or a `container` service that does not answer, no longer keeps the Mac awake for good.

## [0.2.0] - 2026-12-26

### Added

- MCP 2026-07-28, next to the older versions.

### Changed

- An idle server no longer wakes up. It used to look for input every 10 ms, once for each open client session.
- swift-sdk 1.x through [che-mcp-kit-swift](https://github.com/PsychQuant/che-mcp-kit-swift), and Swift 6 language mode. Building needs Swift 6.2.3. The server is built for macOS 15; the `container` CLI already needs macOS 26.

## [0.1.0] - 2026-11-21

### Added

- Seven tools wrapping Apple's `container` CLI (tested with 1.7.1): `container_status`, `container_image_ensure`, `container_run`, `container_job_status`, `container_job_wait`, `container_job_result`, `container_job_cancel`.
- Detached jobs with a `/bin/sh` wrapper that records the exit code to a job-owned mount, with a log marker as fallback.
- Job records on disk, reconciled on startup and on every query, so jobs survive a server restart.
- Logs copied to the host before a job's container is deleted.
- Mount validation (read-only source, writable output, `realpath`, no nesting, no `/` or home, no commas).
- Idle-sleep assertion while jobs run, sleep/wake recording and `host_slept_during_job`.
- Docker only with a single-call `allow_docker: true` while `container` is unavailable.
- `--cli` mode, universal Developer ID build script and `.mcpb` manifest.
