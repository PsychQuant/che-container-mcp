---
name: container-jobs
description: Run Linux commands, test suites and long CI jobs in containers through Apple's `container` CLI with the che-container-mcp tools, instead of `docker run` or `container run` from Bash. Use when asked to run something on Linux, run a project's Linux CI locally (CI parity, the Linux build of a CI check), test in an OCI image (swift, ubuntu, python…, e.g. `swift:6.0.3-noble`), when a project's docs or CLAUDE.md give the step as a `docker run` command, or when a container job would outlast Bash's 10-minute limit. Also covers translating a documented `docker run` into `container_run`, checking a job, waiting on it, reading its result and cancelling it.
allowed-tools:
  - mcp__plugin_che-container-mcp_container__container_status
  - mcp__plugin_che-container-mcp_container__container_image_ensure
  - mcp__plugin_che-container-mcp_container__container_run
  - mcp__plugin_che-container-mcp_container__container_job_status
  - mcp__plugin_che-container-mcp_container__container_job_wait
  - mcp__plugin_che-container-mcp_container__container_job_result
  - mcp__plugin_che-container-mcp_container__container_job_cancel
---

# Container jobs

Prefer these tools over Bash `docker run` / `container run` for anything longer than a quick command: a job returns its id at once, survives a restart of the server, and its exit code, log tail and host-sleep status come back in one result.

## Tools

| Tool | Use |
|---|---|
| `container_status` | Is the service running, which version, is the kernel installed. `start: true` starts a stopped service |
| `container_image_ensure` | Make an image local. Returns `state: "pulling"` (not an error) if the pull outlasts 600 s — call again to keep waiting |
| `container_run` | Start a job: `image`, `command` (argv array), `source_dir` (→ `/src`, read-only), `output_dir` (→ `/out`, writable), `cpus`, `memory`, `env`. Returns `job_id` immediately |
| `container_job_status` | One job or all; running jobs include the last 20 log lines |
| `container_job_wait` | Wait up to `timeout_seconds` (≤ 600). `timed_out: true` is normal for long jobs — call again |
| `container_job_result` | Exit code, elapsed, log tail, full log path, `host_slept_during_job`. Deletes the container after copying its log (`keep_container: true` keeps it) |
| `container_job_cancel` | Stop a job (TERM to its processes, KILL after `grace_seconds`) and delete its container |

## When the docs say `docker run`

A project's docs often give the Linux step as a `docker run` line. Run it with `container_run` instead; do not start Docker Desktop for it (it can stop at a screen that waits for a person, and an unattended job then waits with it). Translate the line:

| `docker run …` | `container_run` |
|---|---|
| the image, e.g. `swift:6.0.3-noble` | `image` (first `container_image_ensure` it) |
| `-v <repo>:/src:ro` (or `-v "$PWD":/src:ro`) | `source_dir` = the repo's absolute path, mounted read-only at `/src` |
| `-v <repo>:/src` (no `:ro`: the step writes into the repo) | `source_dir` and `source_writable: true` |
| `-v <dir>:/out` (a writable mount) | `output_dir`, mounted at `/out` |
| `bash -c '…'` | `command: ["bash", "-c", "…"]` |
| `sh -c '…'` | `command: ["sh", "-c", "…"]`: keep `sh`, many images (alpine, busybox) have no `bash` |
| `-w <dir>` | `workdir` |
| `-e K=V` | `env: {"K": "V"}` |
| `--cpus N`, `-m 16g` | `cpus`, `memory` |
| `--rm` | nothing: `container_job_result` deletes the container |
| `-d` | nothing: every job runs detached; `container_run` returns `job_id` at once |
| `--platform linux/amd64` | no field: `container_run` cannot choose an architecture. `platform` on `container_image_ensure` is used only for a pull; when the image is already local it has no effect. If a step needs a specific architecture, check it with `uname -m` first in `command`, and if it does not match, tell the user instead of reporting the result as that architecture's |
| `-p 8080:80` | no field: a job publishes no ports. A step that needs a port reachable from the Mac does not fit `container_run`; tell the user |
| `--network <name>` | no field: the job uses the container service's default network |

A mount at another path than `/src` or `/out` has no field: mount the repo as `source_dir` and `cd` or copy in the command. Docker is for when `container` is unavailable and the user authorized it for that run (see the last section). The plugin's PreToolUse hook reminds you of this when a Bash command runs `docker run`, `docker build`, `docker exec`, `docker compose` or opens Docker Desktop (`open -a Docker`, `docker desktop start`, `osascript`); it does not block the command, and the reminder reaches you with the command's result, after the command has run. For `docker build`, `docker exec` and `docker compose` there is no che-container-mcp tool (`container_run` starts one command in a new container). Apple's `container` CLI itself has `container build` (builds an image from a Dockerfile) and `container exec` (runs a command in a container that `container` started): consider them before asking for Docker. Compose has no equivalent. Otherwise tell the user, and use Docker only if they authorize it for that run.

## Running a CI suite

Create these tasks with `TaskCreate` before step 1 and mark each completed as it is done. Why: a long job spans many tool calls, and the step most often dropped is the last one — without `container_job_result` the exit code is never read and the container is never removed.

| Task | Kind | Skip when |
|---|---|---|
| `check_service` | mechanical | — |
| `ensure_image` | mechanical | the image was ensured earlier in this session |
| `start_job` | mechanical | — |
| `wait_until_done` | mechanical, repeated | — |
| `read_result` | verification | — |

1. `container_status` — if `stopped`, call it again with `start: true`.
2. `container_image_ensure` with the image (e.g. `swift:6.0.3-noble`).
3. `container_run` with `command: ["bash", "/out/run.sh"]` (or `["sh", "-c", "…"]`), `source_dir` = the repo, `output_dir` = a scratch directory for logs. The source is read-only: a script that builds in place should first `cp -a /src /work && cd /work`.
4. Loop `container_job_wait` with `timeout_seconds: 600` until `timed_out` is false. Report progress to the user between calls; do not poll faster.
5. `container_job_result` with a `tail_lines` large enough for the summary.

## Things that go wrong

- **The image must contain `/bin/sh`.** It wraps the command to record the exit code; the image's ENTRYPOINT is replaced, so put the full command in `command`.
- **`command` is an argv array**, not a shell string. Use `["sh", "-c", "a && b"]` for shell syntax.
- **Mounts are validated before anything starts**: absolute, existing directories; not `/` or the home directory itself; source and output not nested in each other; no commas. A rejected mount returns `invalid_mount` and starts nothing.
- **Sleep**: the server prevents idle sleep while a job runs, but not closing the lid or Maintenance Sleep. If `host_slept_during_job` is `true` or `"unknown"`, the elapsed time is not comparable with other runs.
- **Large downloads inside a container have been seen to stall.** Download big dependencies on the host into `source_dir` or `output_dir` and use them from there.
- **Docker** is used only when a single `container_run` passes `allow_docker: true` and `container` is unavailable. Ask the user before passing it; the authorization covers that one call.
- Errors are `{"error": {"code", "message"}}`; the code says what to do: `image_not_found` → `container_image_ensure`; `runtime_unavailable` → `container_status` with `start: true`; `job_not_finished` → `container_job_wait`.
