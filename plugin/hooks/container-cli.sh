# Sourced by check-mcp.sh and docker-reminder.sh (not a hook itself). bash 3.2 compatible.
#
# resolve_container_cli sets CONTAINER_CLI to the `container` CLI the MCP server uses:
#   1. CHE_CONTAINER_CLI, when set (the tests use it);
#   2. `container_path` in the server's config file, the same file the server reads:
#      $CHE_CONTAINER_MCP_HOME/config.json, or ~/Library/Application Support/che-container-mcp/config.json;
#   3. /usr/local/bin/container.
# A config file that is missing, unreadable, not JSON, or has no non-empty string `container_path`
# leaves the default (the server itself then reports config_invalid; the hooks stay quiet about it).
#
# container_cli_usable is true when CONTAINER_CLI is a regular file that is executable (a
# directory with the x bit does not count).
CHE_CONTAINER_DEFAULT_CLI=/usr/local/bin/container

resolve_container_cli() {
    local state config path
    if [[ -n "${CHE_CONTAINER_CLI:-}" ]]; then
        CONTAINER_CLI="$CHE_CONTAINER_CLI"
        return 0
    fi
    CONTAINER_CLI="$CHE_CONTAINER_DEFAULT_CLI"
    state="${CHE_CONTAINER_MCP_HOME:-}"
    # shellcheck disable=SC2088  # a literal "~/" prefix, expanded below
    if [[ -z "$state" ]]; then
        state="$HOME/Library/Application Support/che-container-mcp"
    elif [[ "$state" == "~" ]]; then
        state="$HOME"
    elif [[ "$state" == "~/"* ]]; then
        state="$HOME/${state#"~/"}"
    fi
    config="$state/config.json"
    [[ -f "$config" && -r "$config" ]] || return 0
    command -v python3 >/dev/null 2>&1 || return 0
    # -I: hooks run in the session's working directory; take modules only from the Python install.
    path=$(python3 -I -c 'import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        value = json.load(f).get("container_path")
except Exception:
    sys.exit(0)
if isinstance(value, str) and value and "\n" not in value:
    print(value)' "$config" 2>/dev/null)
    if [[ -n "$path" ]]; then
        CONTAINER_CLI="$path"
    fi
    return 0
}

container_cli_usable() {
    [[ -f "$CONTAINER_CLI" && -x "$CONTAINER_CLI" ]]
}
