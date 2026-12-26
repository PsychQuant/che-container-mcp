# che-container-mcp

An MCP server that runs Linux container jobs — including ones far longer than a tool call — through Apple's [`container`](https://github.com/apple/container) CLI. No Docker Desktop needed.

- Start a job and get a `job_id` back at once; wait, read the result or cancel later.
- Job state lives on disk, so jobs survive a restart of the server (or of Claude).
- The source directory is mounted read-only by default; the output directory is writable.
- The server says whether the Mac slept while a job ran. It does not keep the Mac awake unless you set `keep_awake`.
- Docker is used only when one `container_run` call explicitly authorizes it and `container` is unavailable.

Tested with `container` **1.7.1** on macOS 26 (Apple Silicon). The CLI's JSON output is still changing between 1.x releases; unknown fields are ignored and a missing required field returns `cli_output_unexpected` with the CLI version.

## Install

Claude Code (the plugin downloads the notarized binary to `~/bin/CheContainerMCP` on first use, at the version the plugin pins):

```bash
/plugin install che-container-mcp --marketplace PsychQuant/che-container-mcp
```

On older Claude Code: `/plugin marketplace add PsychQuant/che-container-mcp`, then `/plugin install che-container-mcp@che-container-mcp`.

The plugin adds the MCP server (tools appear as `mcp__plugin_che-container-mcp_container__*`), a `container-jobs` skill, a `/container-status` command and a SessionStart status line. Claude Desktop: install the `.mcpb` from the release.

## Requirements

- macOS 26 on Apple Silicon, with the `container` CLI installed at `/usr/local/bin/container` (or set `container_path`).
- The service started once (`container system start`, or call `container_status` with `start: true`).
- **Images must contain `/bin/sh`.** Every job runs as `/bin/sh -c <wrapper> che-job <command…>`: the wrapper records the exit code (Apple's `container inspect` does not report one). The image's own `ENTRYPOINT` is replaced, so put the full command in `command`.

## Tools

| Tool | Input | Output |
|---|---|---|
| `container_status` | `start?` (default false) | `cli_path`, `client_version`, `server_version`, `status` (`running`/`stopped`/`unavailable`), `kernel_installed` (`true`/`false`/`"unknown"`), `started_now` |
| `container_image_ensure` | `image`, `platform?` | `image` (normalized, e.g. `docker.io/library/swift:6.0.3-noble`), `state` (`present`/`pulled`/`pulling`), `digest`, `size_bytes` |
| `container_run` | `image`, `command` (array), `source_dir?`, `source_writable?`, `output_dir?`, `cpus?`, `memory?`, `workdir?`, `env?`, `allow_docker?` | `job_id`, `container_name`, `runtime`, `state: "running"`, `started_at`, `mounts` |
| `container_job_status` | `job_id?` (omit for all jobs) | `state`, `runtime`, `image`, `started_at`, `ended_at`, `elapsed_seconds`; running jobs add `tail` (last 20 lines) |
| `container_job_wait` | `job_id`, `timeout_seconds?` (1–600, default 120) | status fields + `timed_out`, `waited_seconds`. A timeout is **not** an error |
| `container_job_result` | `job_id`, `tail_lines?` (1–1000, default 50), `keep_container?` | `exit_code`, `exit_code_source` (`file`/`log_marker`/`none`), `elapsed_seconds`, `tail`, `log_path`, `host_slept_during_job` (`true`/`false`/`"unknown"`), `host_slept_seconds` (`null` when unknown, or for a job that 0.2.0 followed), `container_deleted` |
| `container_job_cancel` | `job_id`, `grace_seconds?` (0–300, default 10) | `state`, `container_deleted`, `log_path` |

Every result carries `runtime` (`container` or `docker`). Errors come back as `{"error": {"code", "message"}}` with one of: `runtime_unavailable`, `kernel_missing`, `image_not_found`, `invalid_mount`, `invalid_argument`, `config_invalid`, `job_not_found`, `job_not_finished`, `cli_timeout`, `cli_failed`, `cli_output_unexpected`, `docker_unavailable`.

Job states: `running`, `exited`, `exited_unknown` (stopped, exit code not recoverable), `cancelled`, `lost` (container gone, no exit code), `failed_to_start`.

### Typical CI run

```text
container_image_ensure {"image": "swift:6.0.3-noble"}
container_run {"image": "swift:6.0.3-noble", "command": ["sh", "-c", "./ci.sh"],
               "source_dir": "/path/to/repo", "output_dir": "/path/to/ci-out"}
container_job_wait {"job_id": "cj-…", "timeout_seconds": 600}     # repeat until timed_out is false
container_job_result {"job_id": "cj-…", "tail_lines": 100}
```

### What runs before a container starts

`container_run` checks, in order: the config file, the CLI, that the service is running, the kernel, that the image is local (it never pulls), and the mounts. Any failure returns its error and starts nothing.

## Mounts

- `source_dir` → `/src`, read-only unless `source_writable: true`. `output_dir` → `/out`, writable. Working directory defaults to `/src`.
- Paths are resolved with `realpath` first. Rejected with `invalid_mount`: relative paths, missing paths, non-directories, `/`, your home directory itself, source and output nested in either direction (including through a symlink), paths inside the server's state directory, and paths containing a comma.
- `env` takes explicit `{"KEY": "value"}` pairs only. Host variables are never inherited; `--env-file`, `--secret` and `--ssh` are not supported. Job records keep the keys, not the values.

## Config

Optional `~/Library/Application Support/che-container-mcp/config.json` (or `$CHE_CONTAINER_MCP_HOME/config.json`):

```json
{
  "container_path": "/usr/local/bin/container",
  "docker_path": "/usr/local/bin/docker",
  "keep_awake": false,
  "defaults": {
    "source_dir": "/path/to/repo",
    "output_dir": "/path/to/ci-out",
    "cpus": 8,
    "memory": "16G",
    "source_mount": "/src",
    "output_mount": "/out",
    "workdir": "/src"
  }
}
```

Built-in defaults: 8 CPUs, 16G memory, `/src`, `/out`. A malformed file makes every tool return `config_invalid` — it never silently falls back.

## Job records

Each job has `jobs/<job_id>/` under the state directory: `job.json` (the record, written atomically), `state/` (mounted at `/.che-job` for the exit code) and `output.log` (the full log, copied when the end of the job is first seen and before its container is deleted). Records are never removed automatically; delete finished job directories by hand when you no longer need them.

## Sleep

Apple's container VMs pause when the Mac sleeps, so a 40-minute CI run can stretch to hours. Whether the Mac may sleep is up to you: by default the server leaves the sleep settings alone, also while a job runs.

To keep the Mac awake for jobs, set `"keep_awake": true` in the config. While a job runs, the server then holds a `PreventUserIdleSystemSleep` assertion, the same kind as `caffeinate -i`. Switching it off lets go within 15 seconds. The server that started the job does this, and any server that is opened, or asked about the job, while the job runs; when all of these end, the Mac may sleep. It does **not** prevent closing the lid or Maintenance Sleep. When the `container` service has not answered for five minutes, the server lets go. For one long job, `caffeinate -i` in a terminal does the same without the setting.

`host_slept_during_job` compares the system's own count of the time asleep at the start of the job with the one at the moment its end is first seen. Nothing has to watch the job, so it also holds when no server was running. It is `"unknown"` when the elapsed time may or may not include a sleep: the Mac slept after the job ended and nobody had asked before, the end itself was only noticed (`ended_at_source` is `observed`) after a sleep, or the Mac was started again. Not tried yet: a real sleep of the Mac during a real job.

Between two calls the server does nothing, unless `keep_awake` is on and a job runs.

A server of version 0.2.0 that is still open in another session keeps the Mac awake for running jobs, whatever `keep_awake` says. Open that session again to get this version.

## Known issues

- Large downloads inside a container have been seen to stall (DNS and TCP fine, transfer stopped) while the same file downloads quickly on the host. Download large dependencies on the host into the source or output directory and mount them.

## Docker

Pass `allow_docker: true` to one `container_run` call. Docker is used only if `container` is unavailable (CLI missing or service not running); the authorization is not stored and covers only that call. Later status, wait, result and cancel calls for that job use Docker automatically. When `container` is available, `allow_docker` changes nothing.

## Build and test

```bash
make build          # debug build
make test           # unit tests (live tests are skipped)
make test-live      # integration tests against the real container service
DEVELOPER_ID=… NOTARY_PROFILE=… make release-signed   # universal, signed, notarized, packed
DEVELOPER_ID=… make release-signed-local              # same, without notarization
```

CLI mode for scripts: `CheContainerMCP --cli container_status` or `CheContainerMCP --cli container_run '{"image": "…", "command": ["true"]}'`.

## License

MIT
