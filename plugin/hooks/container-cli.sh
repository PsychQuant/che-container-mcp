# Sourced by check-mcp.sh and docker-reminder.sh (not a hook itself). bash 3.2 compatible.
#
# resolve_container_cli sets CONTAINER_CLI to the `container` CLI, found the way the MCP server
# finds it, with one variable before that which only the hooks read:
#   1. CHE_CONTAINER_CLI, when set (the tests use it; the server does not read it);
#   2. `container_path` in the server's config file, the same file the server reads:
#      $CHE_CONTAINER_MCP_HOME/config.json, or ~/Library/Application Support/che-container-mcp/config.json;
#   3. /usr/local/bin/container (CHE_CONTAINER_DEFAULT_CLI replaces this default; test only, see below).
# A config file that is missing, unreadable, not JSON, or has no usable `container_path` leaves
# the default (the server itself then reports config_invalid; the hooks stay quiet about it).
#
# Each of CHE_CONTAINER_CLI, CHE_CONTAINER_MCP_HOME (after "~" is expanded) and `container_path`
# counts only when it is an absolute path (starts with "/") without a line break: check-mcp.sh runs
# the CLI and both hooks run in the session's working directory, so a relative path would pick a
# file there, and a line break would reach the reminder's text. A CHE_CONTAINER_CLI that does not
# count is ignored (as if unset); a CHE_CONTAINER_MCP_HOME that does not count means no config file
# is read; a `container_path` that does not count leaves the default.
#
# container_cli_usable is true when CONTAINER_CLI is a regular file that is executable (a
# directory with the x bit does not count).
#
# CHE_CONTAINER_DEFAULT_CLI is for the tests only (scripts/tests/docker-reminder-hook-test.sh): it
# replaces /usr/local/bin/container as the default, so that a test whose path is refused and falls
# back to the default runs a fake CLI, never the real one. It counts only when absolute and without
# a line break; otherwise the default stays /usr/local/bin/container. The server does not read it.

# absolute_path <value> — true when the value starts with "/" and has no line break.
absolute_path() {
    local nl=$'\n' cr=$'\r'
    case "$1" in
        *"$nl"*|*"$cr"*) return 1 ;;
        /*) return 0 ;;
    esac
    return 1
}

if [[ -z "${CHE_CONTAINER_DEFAULT_CLI:-}" ]] || ! absolute_path "$CHE_CONTAINER_DEFAULT_CLI"; then
    CHE_CONTAINER_DEFAULT_CLI=/usr/local/bin/container
fi

resolve_container_cli() {
    local state config path
    if [[ -n "${CHE_CONTAINER_CLI:-}" ]] && absolute_path "$CHE_CONTAINER_CLI"; then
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
    absolute_path "$state" || return 0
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
if isinstance(value, str) and value.startswith("/") and "\n" not in value and "\r" not in value:
    print(value)' "$config" 2>/dev/null)
    if [[ -n "$path" ]]; then
        CONTAINER_CLI="$path"
    fi
    return 0
}

container_cli_usable() {
    [[ -f "$CONTAINER_CLI" && -x "$CONTAINER_CLI" ]]
}
