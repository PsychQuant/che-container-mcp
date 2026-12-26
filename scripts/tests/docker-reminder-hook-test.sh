#!/bin/bash
# Tests for plugin/hooks/docker-reminder.sh (PreToolUse, matcher Bash) and the Docker lines of
# plugin/hooks/check-mcp.sh (SessionStart) — che-container-mcp#1.
#
# What the hooks must do:
# - docker-reminder.sh: when a Bash command runs `docker run|build|exec|compose` or opens Docker
#   Desktop (`open -a Docker`, `open …/Docker.app`, `docker desktop start`, `osascript`), print a
#   PreToolUse additionalContext reminder. `docker run` points to container_run with the
#   translation; build/exec/compose say the plugin's tools cannot do it; opening Docker Desktop
#   says not to. Every reminder keeps "do not start Docker Desktop" and "the user authorized Docker
#   for this run"; the reminders for docker run and Docker Desktop keep "only if `container` is
#   unavailable". build and exec name `container build` and `container exec`; a command that does
#   several of these gets the advice for each. It only reminds: exit 0 (also when its Python
#   fails), no permissionDecision.
#   Silent for commands that only mention docker (`grep docker README.md`, `echo docker`), for
#   unreadable input, and when the `container` CLI is not installed (not a regular executable
#   file). A command without "ocker" ends in bash, without starting Python, even when the path,
#   working directory or description in the input contains docker.
# - Both hooks find the CLI the way the MCP server does: `container_path` in
#   $CHE_CONTAINER_MCP_HOME/config.json or ~/Library/Application Support/che-container-mcp/config.json,
#   else /usr/local/bin/container; CHE_CONTAINER_CLI (read only by the hooks) comes first. Each of
#   the three counts only as an absolute path without a line break.
# - check-mcp.sh: when the `container` CLI is installed, one more line says Linux container work
#   uses container_run, not Docker Desktop; no such line when the CLI is missing.
# - Both: their Python runs isolated (`python3 -I`), so files in the working directory, PYTHON*
#   variables and the user's site-packages do not affect them.
#
# Hermetic: CHE_CONTAINER_CLI points both hooks at a fake `container` (a shell script), HOME is a
# temp dir so check-mcp.sh finds no binary and makes no network call. CHE_CONTAINER_DEFAULT_CLI
# (exported below, read only by container-cli.sh, for tests only) replaces the default
# /usr/local/bin/container with another fake, so a test whose path is refused and falls back to the
# default never runs the real CLI. No test may unset it.
# Run: bash scripts/tests/docker-reminder-hook-test.sh
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
HOOK="$PROJECT_DIR/plugin/hooks/docker-reminder.sh"
STATUS_HOOK="$PROJECT_DIR/plugin/hooks/check-mcp.sh"
HOOKS_JSON="$PROJECT_DIR/plugin/hooks/hooks.json"
SKILL="$PROJECT_DIR/plugin/skills/container-jobs/SKILL.md"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/docker-reminder-test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0
ok()  { echo "✓ $1"; PASS=$((PASS+1)); }
bad() { echo "✗ $1"; FAIL=$((FAIL+1)); }

# A fake `container` CLI: `system status --format json` reports running, `--version` a version.
FAKE_CLI="$TMP/bin/container"
mkdir -p "$TMP/bin" "$TMP/home"
cat > "$FAKE_CLI" <<'EOF'
#!/bin/bash
case "$*" in
    "system status --format json") echo '{"status":"running"}' ;;
    --version) echo "container CLI version 1.7.1" ;;
esac
EOF
chmod +x "$FAKE_CLI"
MISSING_CLI="$TMP/bin/no-such-container"
# The default CLI for every hook run here: like FAKE_CLI, and it leaves a marker when it runs.
DEFAULT_CLI="$TMP/default/bin/container"
DEFAULT_RAN="$TMP/default-cli-ran"
mkdir -p "$(dirname "$DEFAULT_CLI")"
{ printf '#!/bin/sh\n: > "%s"\n' "$DEFAULT_RAN"; sed 1d "$FAKE_CLI"; } > "$DEFAULT_CLI"
chmod +x "$DEFAULT_CLI"
export CHE_CONTAINER_DEFAULT_CLI="$DEFAULT_CLI"

# hook_input <command> — a PreToolUse JSON for a Bash call.
hook_input() {
    python3 -c 'import json,sys; print(json.dumps({"session_id": "t", "hook_event_name": "PreToolUse", "tool_name": "Bash", "tool_input": {"command": sys.argv[1]}}))' "$1"
}

# run_hook <cli path> <command> — feeds the hook a PreToolUse JSON for a Bash call; sets OUT and RC.
run_hook() {
    local input
    input=$(hook_input "$2")
    if [ ! -f "$HOOK" ]; then OUT=""; RC=127; return; fi
    OUT=$(printf '%s' "$input" | CHE_CONTAINER_CLI="$1" bash "$HOOK" 2>/dev/null)
    RC=$?
}

# run_hook_env <command> [VAR=value…] — like run_hook, but without CHE_CONTAINER_CLI, so the hook
# looks for the CLI itself; the variables are set for the hook.
run_hook_env() {
    local input
    input=$(hook_input "$1")
    shift
    if [ ! -f "$HOOK" ]; then OUT=""; RC=127; return; fi
    OUT=$(printf '%s' "$input" | env -u CHE_CONTAINER_CLI -u CHE_CONTAINER_MCP_HOME "$@" bash "$HOOK" 2>/dev/null)
    RC=$?
}

# context — the additionalContext of OUT, or nothing.
context() {
    printf '%s' "$OUT" | python3 -c 'import json,sys; print(json.load(sys.stdin)["hookSpecificOutput"]["additionalContext"])' 2>/dev/null
}

# The two sentences every reminder keeps.
NO_DESKTOP="Do not start Docker Desktop: it can stop at a screen that waits for a person."
AUTHORIZED="the user authorized Docker for this run"
# The reminders for docker run and Docker Desktop keep the condition that container is unavailable.
ONLY_IF_UNAVAILABLE="Use Docker only if \`container\` is unavailable and $AUTHORIZED."

# says <kind> <command> — reminds, keeps both sentences, and gives the advice for its kind:
# run (container_run and the translation), cannot (the plugin's tools cannot do it), desktop.
says() {
    local kind="$1" ctx missing=""
    run_hook "$FAKE_CLI" "$2"
    ctx=$(context)
    if [ "$RC" -ne 0 ] || [ -z "$ctx" ]; then bad "$kind: $(label "$2") (exit $RC, output: ${OUT:-<none>})"; return; fi
    case "$ctx" in *"$NO_DESKTOP"*) ;; *) missing="$missing [no 'do not start Docker Desktop']" ;; esac
    case "$ctx" in *"$AUTHORIZED"*) ;; *) missing="$missing [no 'user authorized Docker']" ;; esac
    case "$kind" in
        run|desktop) case "$ctx" in *"$ONLY_IF_UNAVAILABLE"*) ;; *) missing="$missing [no 'only if container is unavailable']" ;; esac ;;
    esac
    case "$kind" in
        run)     case "$ctx" in *"use che-container-mcp's container_run"*source_dir*source_writable*'["sh", "-c"'*) ;; *) missing="$missing [no container_run translation]" ;; esac
                 case "$ctx" in *"cannot do this"*) missing="$missing [says the tools cannot]" ;; esac ;;
        cannot)  case "$ctx" in *"tools cannot do this"*"Tell the user"*) ;; *) missing="$missing [does not say the tools cannot]" ;; esac
                 case "$ctx" in *source_dir*) missing="$missing [gives the docker run translation]" ;; esac ;;
        desktop) case "$ctx" in *"cannot do this"*|*source_dir*) missing="$missing [run/cannot advice]" ;; esac ;;
    esac
    if [ -z "$missing" ]; then ok "$kind: $(label "$2")"; else bad "$kind: $(label "$2")$missing"; fi
}

# A command on one line, for the test names.
label() { printf '%s' "${1//$'\n'/\\n}"; }

reminds() {
    run_hook "$FAKE_CLI" "$1"
    if [ "$RC" -ne 0 ]; then bad "reminds: $(label "$1") (exit $RC)"; return; fi
    if printf '%s' "$OUT" | python3 -c '
import json, sys
o = json.load(sys.stdin)["hookSpecificOutput"]
assert o["hookEventName"] == "PreToolUse"
assert "container_run" in o["additionalContext"]
assert "permissionDecision" not in o
' 2>/dev/null; then ok "reminds: $(label "$1")"; else bad "reminds: $(label "$1") (output: ${OUT:-<none>})"; fi
}

silent() {
    run_hook "${2:-$FAKE_CLI}" "$1"
    if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then ok "silent${2:+ (no CLI)}: $(label "$1")"
    else bad "silent${2:+ (no CLI)}: $(label "$1") (exit $RC, output: ${OUT:-<none>})"; fi
}

echo "== docker-reminder.sh: commands that remind"
reminds 'docker run --rm -v "$PWD":/src:ro swift:6.0.3-noble bash -c "swift build && swift test"'
reminds 'docker build -t app .'
reminds 'docker exec -it app bash'
reminds 'docker compose up -d'
reminds 'docker-compose up'
reminds 'docker container run --rm alpine true'
reminds 'docker buildx build .'
reminds '/usr/local/bin/docker run --rm alpine true'
reminds 'docker --context desktop-linux run --rm alpine true'
reminds 'cd /tmp/proj && docker run --rm alpine true'
reminds 'DOCKER_BUILDKIT=1 docker build .'
reminds 'sudo docker run --rm alpine true'
reminds 'caffeinate -i docker run --rm alpine true'
reminds 'IMG=$(docker build -q .)'
reminds "bash -c 'docker run --rm alpine true'"
reminds "bash -lc 'docker build .'"
reminds 'make check; docker run --rm alpine true | tee log'
reminds 'open -a Docker'
reminds 'open -a "Docker"'
reminds 'open -a Docker.app'
reminds 'open -ga Docker'
reminds 'open /Applications/Docker.app'
reminds 'open -b com.docker.docker'
reminds 'open -a "Docker Desktop"'
reminds 'if true; then docker run --rm alpine true; fi'
reminds 'if docker build .; then echo ok; fi'
reminds 'if false; then :; elif true; then docker run x; fi'
reminds 'if false; then :; else docker run x; fi'
reminds 'for i in 1; do docker run x; done'
reminds 'while true; do docker exec app true; done'
reminds 'until false; do docker compose up; done'
reminds '{ docker run x; }'
reminds '! docker run x'
reminds '( docker run x )'
reminds 'sudo -u root docker run --rm alpine true'
reminds 'nice -n 5 docker run --rm alpine true'
reminds 'timeout 600 docker run --rm alpine true'
reminds 'timeout -s KILL 600 docker build .'

echo "== docker-reminder.sh: commands that stay silent"
silent 'grep docker README.md'
silent 'echo docker'
silent 'echo "docker run"'
silent 'git commit -m "docker run is replaced by container_run"'
silent 'docker ps'
silent 'docker images'
silent 'docker version'
silent 'cat Dockerfile'
silent 'open README.md'
silent 'open -a Safari https://docker.com'
silent 'ls'
silent 'rg "docker build" docs/'
silent 'if true; then echo docker run; fi'
silent 'timeout 600 echo docker run'
silent 'sudo -u docker ls'

echo "== docker-reminder.sh: comments end at the newline and start only where a word starts"
reminds $'cd /proj  # repo root\ndocker run --rm swift:6.0.3-noble swift test'
reminds $'sleep 1 # wait\nopen -a Docker'
reminds $'# don\'t forget\nopen -a Docker'
reminds $'make check  # don\'t stop\nopen -a Docker'
reminds 'echo $#; docker run x'
reminds 'curl http://a/#frag && docker run x'
reminds 'echo ${#A}; docker compose up'
reminds 'echo $(id)#x && docker run x'
silent '# docker run x'
silent $'ls  # later: docker run x; open -a Docker\nmake check'

echo "== docker-reminder.sh: a backslash before the newline continues the line"
reminds $'cd /tmp && \\\ndocker run x'
reminds $'cd /tmp && \\\n  docker run x'
reminds $'docker \\\n  run x'
reminds $'docker run --rm \\\n  -v "$PWD":/src:ro \\\n  swift:6.0.3-noble swift test'
silent $'echo \\\ndocker run x'

echo "== docker-reminder.sh: command substitution inside double quotes"
reminds 'IMG="$(docker build -q .)"'
reminds 'echo "$(docker run x)"'
reminds 'out="`docker run x`"'
reminds 'echo "a ($(echo "b $(docker run x) c")) d"'
reminds $'echo "$(cd /proj  # don\'t (\ndocker run x)"'
reminds 'bash -c "echo \$(docker run x)"'
reminds 'bash -c "echo \`docker run x\`"'
reminds 'echo "$( (cd /tmp; pwd); docker run x)"'
silent 'echo "$(git log -1) docker run x"'
silent 'echo "\$(docker run x) \`docker run x\`"'
silent "echo '\$(docker run x)'"

echo "== docker-reminder.sh: here-documents"
# Text for another program, given in a substitution: not a command.
silent $'git commit -m "$(cat <<\'EOF\'\nfeat: it\'s "container" now :)\n\ndocker run x\n`docker build .`\nEOF\n)"'
silent $'gh pr create --body "$(cat <<-EOF\n\tdon\'t\n\tdocker run x\n\tEOF\n)" && make check'
reminds $'git commit -m "$(cat <<EOF\nit\'s done\nEOF\n)"\ndocker run x'
# Elsewhere the lines still count: they may be a script that this command writes or runs.
reminds $'cat > ci.sh <<\'EOF\'\ndocker run x\nEOF'
reminds $'bash <<EOF\nopen -a Docker\nEOF'
# Quotes in the lines do not reach the commands after them.
reminds $'cat > notes.md <<EOF\nit\'s\nEOF\nopen -a Docker'
reminds $'cat > notes.md <<EOF\nit\'s\nEOF\ndocker run x'
reminds $'cat > notes.md <<EOF\nit\'s\nEOF\ndocker-compose up'
reminds $'echo $((1<<3))\ndocker run x'
reminds $'echo "$(cat <<<x\ndocker run y\nx\n)"'

echo "== docker-reminder.sh: unbalanced quotes fall back to a pattern"
reminds 'docker run "x'
reminds 'open -a Docker "x'
reminds "open -ga 'Docker Desktop' 'x"
reminds 'open /Applications/Docker.app "x'
reminds 'open -b com.docker.docker "x'
silent 'open -a Safari "x docker'
silent 'grep docker "README.md'

echo "== docker-reminder.sh: Docker Desktop started by docker desktop or osascript"
reminds 'docker desktop start'
reminds 'docker desktop restart'
reminds "osascript -e 'tell application \"Docker\" to activate'"
reminds "osascript -e 'tell application \"Docker Desktop\" to launch'"
reminds "osascript -e 'launch application \"Docker\"'"
reminds "osascript -e 'activate application \"Docker\"'"
reminds "osascript -e 'run application \"Docker\"'"
reminds "osascript -e 'tell application id \"com.docker.docker\" to activate'"
reminds "osascript -e 'tell application \"Docker\"' -e 'activate' -e 'end tell'"
reminds 'osascript -e "tell application \"Docker\" to activate"'
reminds "osascript -l JavaScript -e 'Application(\"Docker\").activate()'"
reminds "osascript -e 'tell application \"Docker\" to activate"
reminds 'docker desktop start "x'
reminds "osascript -e 'tell app \"Docker\" to activate'"
reminds "osascript -e 'activate app \"Docker\"'"
reminds "osascript -e 'tell app \"Docker Desktop\"' -e 'activate' -e 'end tell'"
# Without -e or a script file, osascript reads its script from standard input.
reminds $'osascript <<EOF\ntell application "Docker" to activate\nEOF'
reminds $'osascript - <<\'EOF\'\ntell app "Docker" to activate\nEOF'
reminds $'osascript <<-EOF\n\tactivate app "Docker"\n\tEOF'
reminds $'osascript -l JavaScript <<EOF\nApplication("Docker").activate()\nEOF'
reminds $'cat <<EOF | osascript\nlaunch application "Docker"\nEOF'
reminds "osascript <<< 'tell app \"Docker\" to activate'"
silent 'docker desktop status'
silent "osascript -e 'tell application \"Docker\" to quit'"
silent "osascript -e 'tell application \"Docker\"' -e quit -e 'end tell'"
silent "osascript -e 'tell app \"Docker\"' -e 'quit' -e 'end tell'"
silent $'osascript <<EOF\ntell application "Docker"\n  quit\nend tell\nEOF'
silent $'osascript <<EOF\ntell application "Docker" to quit\nEOF'
silent "osascript -l JavaScript -e 'Application(\"Docker\").quit()'"
silent $'osascript cleanup.scpt <<EOF\ntell application "Docker" to activate\nEOF'
silent $'cat > notes.txt <<EOF\ntell app "Docker" to activate\nEOF'
silent "echo 'tell app \"Docker\" to activate'"
silent "osascript -e 'tell application \"Finder\" to activate'"
silent "osascript -e 'if application \"Docker\" is running then beep'"
silent "echo 'tell application \"Docker\" to activate'"

echo "== docker-reminder.sh: the reminder depends on what the command does"
says run 'docker run --rm alpine true'
says run 'docker container run --rm alpine true'
says run "bash -c 'docker run x'"
says cannot 'docker build -t app .'
says cannot 'docker image build .'
says cannot 'docker buildx build .'
says cannot 'docker exec -it app bash'
says cannot 'docker container exec app true'
says cannot 'docker compose up -d'
says cannot 'docker-compose up'
says desktop 'open -a Docker'
says desktop 'open -b com.docker.docker'
says desktop 'docker desktop start'
says desktop "osascript -e 'tell application \"Docker\" to activate'"
says desktop 'open -a Docker "x'
says desktop "osascript -e 'tell app \"Docker\" to activate'"

# has <test name> <command> <text>… — reminds and the reminder contains each text; "!text" must be absent.
has() {
    local name="$1" cmd="$2" ctx want missing=""
    shift 2
    run_hook "$FAKE_CLI" "$cmd"
    ctx=$(context)
    if [ "$RC" -ne 0 ] || [ -z "$ctx" ]; then bad "$name: $(label "$cmd") (exit $RC, output: ${OUT:-<none>})"; return; fi
    for want in "$@"; do
        case "$want" in
            !*) case "$ctx" in *"${want#!}"*) missing="$missing [has '${want#!}']" ;; esac ;;
            *)  case "$ctx" in *"$want"*) ;; *) missing="$missing [no '$want']" ;; esac ;;
        esac
    done
    if [ -z "$missing" ]; then ok "$name: $(label "$cmd")"; else bad "$name: $(label "$cmd")$missing"; fi
}

echo "== docker-reminder.sh: build and exec name what Apple's container CLI has"
has "build names container build" 'docker build -t app .' '`container build`' 'Dockerfile' '!`container exec`' '!Compose has no'
has "buildx names container build" 'docker buildx build .' '`container build`'
has "exec names container exec" 'docker exec -it app bash' '`container exec`' '!`container build`'
has "container exec names container exec" 'docker container exec app true' '`container exec`'
has "compose has no equivalent" 'docker compose up -d' 'Compose has no equivalent' '!`container build`' '!`container exec`'
has "docker-compose has no equivalent" 'docker-compose up' 'Compose has no equivalent'

echo "== docker-reminder.sh: a command with several uses gets the advice for each"
has "build then run" 'docker build -t app . && docker run --rm app' \
    '`docker build`, `docker run`' 'source_dir' 'source_writable' "$ONLY_IF_UNAVAILABLE" \
    "tools cannot do this for \`docker build\`" '`container build`' "$NO_DESKTOP"
has "run then exec" 'docker run -d --name app x; docker exec app true' \
    '`docker run`, `docker exec`' 'source_dir' "tools cannot do this for \`docker exec\`" '`container exec`' '!`container build`'
has "exec and open Docker" $'open -a Docker\ndocker exec app true' \
    '`open -a Docker`, `docker exec`' "$ONLY_IF_UNAVAILABLE" "tools cannot do this for \`docker exec\`" '!source_dir'
has "build, exec and compose" 'docker build . && docker exec a b && docker compose up' \
    '`container build`' '`container exec`' 'Compose has no equivalent' '!source_dir'
has "the same use twice is named once" 'docker run a; docker run b' '`docker run`, but' '!`docker run`, `docker run`'
# The two sentences appear once each, whatever the mix.
run_hook "$FAKE_CLI" 'docker build . && docker run x && open -a Docker'
CTX=$(context)
N_DESKTOP=$(printf '%s' "$CTX" | grep -oF "$NO_DESKTOP" | wc -l | tr -d ' ')
if [ "$N_DESKTOP" = 1 ]; then ok "build, run and Docker Desktop: 'do not start Docker Desktop' once"; else bad "build, run and Docker Desktop: 'do not start Docker Desktop' $N_DESKTOP times"; fi

echo "== docker-reminder.sh: no container CLI"
silent 'docker run --rm alpine true' "$MISSING_CLI"
silent 'open -a Docker' "$MISSING_CLI"
silent 'docker compose up' "$MISSING_CLI"

DIR_CLI="$TMP/bin/container-dir"
mkdir -p "$DIR_CLI"
chmod 755 "$DIR_CLI"
silent 'docker run --rm alpine true' "$DIR_CLI"
NOEXEC_CLI="$TMP/bin/container-noexec"
printf '#!/bin/sh\n' > "$NOEXEC_CLI"
chmod 644 "$NOEXEC_CLI"
silent 'docker run --rm alpine true' "$NOEXEC_CLI"

echo "== both hooks read container_path from the server's config file"
# A temp HOME whose config puts the CLI somewhere else than /usr/local/bin/container.
CFG_HOME="$TMP/cfg-home"
CFG_STATE="$CFG_HOME/Library/Application Support/che-container-mcp"
ELSEWHERE_CLI="$TMP/elsewhere/bin/container"
mkdir -p "$CFG_STATE" "$(dirname "$ELSEWHERE_CLI")" "$TMP/state-dir" "$CFG_HOME/state"
cp "$FAKE_CLI" "$ELSEWHERE_CLI"
write_config() { python3 -c 'import json,sys; json.dump({"container_path": sys.argv[2]}, open(sys.argv[1], "w"))' "$1" "$2"; }
write_config "$CFG_STATE/config.json" "$ELSEWHERE_CLI"

# names_cli <test name> <cli path> — the reminder names that CLI.
names_cli() {
    if [ "$RC" -eq 0 ] && context | grep -qF "($2)"; then ok "$1"; else bad "$1 (exit $RC, output: ${OUT:-<none>})"; fi
}
run_hook_env 'docker run --rm alpine true' HOME="$CFG_HOME"
names_cli "reminder: container_path from ~/Library/Application Support/che-container-mcp/config.json" "$ELSEWHERE_CLI"
write_config "$TMP/state-dir/config.json" "$ELSEWHERE_CLI"
run_hook_env 'docker run --rm alpine true' HOME="$TMP/home" CHE_CONTAINER_MCP_HOME="$TMP/state-dir"
names_cli "reminder: container_path from \$CHE_CONTAINER_MCP_HOME/config.json" "$ELSEWHERE_CLI"
write_config "$CFG_HOME/state/config.json" "$ELSEWHERE_CLI"
run_hook_env 'docker run --rm alpine true' HOME="$CFG_HOME" CHE_CONTAINER_MCP_HOME="~/state"
names_cli "reminder: CHE_CONTAINER_MCP_HOME=~/state expands ~" "$ELSEWHERE_CLI"
OUT=$(printf '%s' "$(hook_input 'docker run x')" | env -u CHE_CONTAINER_MCP_HOME HOME="$CFG_HOME" CHE_CONTAINER_CLI="$FAKE_CLI" bash "$HOOK" 2>/dev/null); RC=$?
names_cli "reminder: CHE_CONTAINER_CLI wins over the config" "$FAKE_CLI"

OUT=$(env -u CHE_CONTAINER_CLI -u CHE_CONTAINER_MCP_HOME HOME="$CFG_HOME" bash "$STATUS_HOOK" 2>/dev/null)
if printf '%s' "$OUT" | grep -qF "container service running" && printf '%s' "$OUT" | grep -F container_run | grep -qF "Docker Desktop"
then ok "status: container_path from the config → service line and container_run line"
else bad "status: container_path from the config not used (output: $OUT)"; fi

# A config whose container_path is missing or a directory: that is the CLI the server would use,
# so there is nothing to point to.
write_config "$TMP/state-dir/config.json" "$TMP/elsewhere/bin/no-such-container"
run_hook_env 'docker run --rm alpine true' HOME="$TMP/home" CHE_CONTAINER_MCP_HOME="$TMP/state-dir"
if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then ok "reminder: container_path names a missing file → silent"; else bad "reminder: container_path missing (exit $RC, output: $OUT)"; fi
write_config "$TMP/state-dir/config.json" "$DIR_CLI"
run_hook_env 'docker run --rm alpine true' HOME="$TMP/home" CHE_CONTAINER_MCP_HOME="$TMP/state-dir"
if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then ok "reminder: container_path names a directory → silent"; else bad "reminder: container_path is a directory (exit $RC, output: $OUT)"; fi
OUT=$(env -u CHE_CONTAINER_CLI HOME="$TMP/home" CHE_CONTAINER_MCP_HOME="$TMP/state-dir" bash "$STATUS_HOOK" 2>/dev/null)
if printf '%s' "$OUT" | grep -qF "not found at $DIR_CLI"; then ok "status: container_path names a directory → CLI not found"
else bad "status: a directory accepted as the CLI (output: $OUT)"; fi
OUT=$(HOME="$TMP/home" CHE_CONTAINER_CLI="$DIR_CLI" bash "$STATUS_HOOK" 2>/dev/null)
if printf '%s' "$OUT" | grep -qF "not found at $DIR_CLI"; then ok "status: CHE_CONTAINER_CLI names a directory → CLI not found"
else bad "status: CHE_CONTAINER_CLI directory accepted (output: $OUT)"; fi

# A config that is not usable leaves the default (here the fake DEFAULT_CLI, in place of
# /usr/local/bin/container).
for bad_config in '{oops' '[]' '{"container_path": 3}' '{"container_path": ""}' '{}'; do
    printf '%s' "$bad_config" > "$TMP/state-dir/config.json"
    run_hook_env 'docker run --rm alpine true' HOME="$TMP/home" CHE_CONTAINER_MCP_HOME="$TMP/state-dir"
    names_cli "reminder: config $bad_config → default CLI" "$DEFAULT_CLI"
done

echo "== the three paths count only when absolute and without a line break"
# A working directory with a fake CLI and a config at relative paths: the hooks run in the
# session's directory, so a relative path would pick these files.
REL_DIR="$TMP/rel-cwd"
REL_RAN="$TMP/rel-cli-ran"
mkdir -p "$REL_DIR/bin" "$REL_DIR/state"
# Like FAKE_CLI, and it leaves a marker when it runs.
{ printf '#!/bin/sh\n: > "%s"\n' "$REL_RAN"; sed 1d "$FAKE_CLI"; } > "$REL_DIR/bin/container"
chmod +x "$REL_DIR/bin/container"
# A CLI that leaves a marker when check-mcp.sh runs it.
RAN_MARK="$TMP/cli-ran"
RAN_CLI="$TMP/ran/bin/container"
mkdir -p "$(dirname "$RAN_CLI")"
printf '#!/bin/sh\n: > "%s"\n' "$RAN_MARK" > "$RAN_CLI"
chmod +x "$RAN_CLI"
write_config "$REL_DIR/state/config.json" "$RAN_CLI"
# A real executable whose path has a newline.
NL_CLI="$TMP/new"$'\n'"line/container"
mkdir -p "$(dirname "$NL_CLI")"
cp "$FAKE_CLI" "$NL_CLI"

# not_used <test name> <rejected cli> — the reminder (if any) does not name that CLI.
not_used() {
    local ctx
    ctx=$(context)
    if [ "$RC" -ne 0 ]; then bad "$1 (exit $RC)"; return; fi
    case "$ctx" in *"($2)"*) bad "$1 (the reminder names it: $(label "$ctx"))" ;; *) ok "$1" ;; esac
}
OUT=$(printf '%s' "$(hook_input 'docker run x')" | (cd "$REL_DIR" && env -u CHE_CONTAINER_MCP_HOME HOME="$TMP/home" CHE_CONTAINER_CLI=bin/container bash "$HOOK") 2>/dev/null); RC=$?
not_used "reminder: a relative CHE_CONTAINER_CLI is ignored" "bin/container"
OUT=$(printf '%s' "$(hook_input 'docker run x')" | env -u CHE_CONTAINER_MCP_HOME HOME="$TMP/home" CHE_CONTAINER_CLI="$NL_CLI" bash "$HOOK" 2>/dev/null); RC=$?
not_used "reminder: a CHE_CONTAINER_CLI with a newline is ignored" "$NL_CLI"
OUT=$(printf '%s' "$(hook_input 'docker run x')" | (cd "$REL_DIR" && env -u CHE_CONTAINER_CLI HOME="$TMP/home" CHE_CONTAINER_MCP_HOME=state bash "$HOOK") 2>/dev/null); RC=$?
not_used "reminder: a relative CHE_CONTAINER_MCP_HOME is not read" "$RAN_CLI"
write_config "$TMP/state-dir/config.json" "bin/container"
OUT=$(printf '%s' "$(hook_input 'docker run x')" | (cd "$REL_DIR" && env -u CHE_CONTAINER_CLI HOME="$TMP/home" CHE_CONTAINER_MCP_HOME="$TMP/state-dir" bash "$HOOK") 2>/dev/null); RC=$?
not_used "reminder: a relative container_path is ignored" "bin/container"
write_config "$TMP/state-dir/config.json" "$NL_CLI"
OUT=$(printf '%s' "$(hook_input 'docker run x')" | env -u CHE_CONTAINER_CLI HOME="$TMP/home" CHE_CONTAINER_MCP_HOME="$TMP/state-dir" bash "$HOOK" 2>/dev/null); RC=$?
not_used "reminder: a container_path with a newline is ignored" "$NL_CLI"
# check-mcp.sh runs the CLI: a relative CHE_CONTAINER_MCP_HOME must not make it run one from the
# working directory's config.
# Each refused path falls back to the default, the fake DEFAULT_CLI: its marker shows that check-mcp.sh
# ran it, so the real /usr/local/bin/container was not run.
rm -f "$RAN_MARK" "$DEFAULT_RAN"
(cd "$REL_DIR" && env -u CHE_CONTAINER_CLI HOME="$TMP/home" CHE_CONTAINER_MCP_HOME=state bash "$STATUS_HOOK" >/dev/null 2>&1)
if [ ! -e "$RAN_MARK" ]; then ok "status: a relative CHE_CONTAINER_MCP_HOME does not run the CLI its config names"
else bad "status: a relative CHE_CONTAINER_MCP_HOME ran the CLI from the working directory's config"; fi
if [ -e "$DEFAULT_RAN" ]; then ok "status: a relative CHE_CONTAINER_MCP_HOME → the default CLI (the test's fake) is run"
else bad "status: a relative CHE_CONTAINER_MCP_HOME did not run the test's default CLI"; fi
rm -f "$REL_RAN" "$DEFAULT_RAN"
(cd "$REL_DIR" && env -u CHE_CONTAINER_MCP_HOME HOME="$TMP/home" CHE_CONTAINER_CLI=bin/container bash "$STATUS_HOOK" >/dev/null 2>&1)
if [ ! -e "$REL_RAN" ]; then ok "status: a relative CHE_CONTAINER_CLI is not run"
else bad "status: a relative CHE_CONTAINER_CLI was run"; fi
if [ -e "$DEFAULT_RAN" ]; then ok "status: a relative CHE_CONTAINER_CLI → the default CLI (the test's fake) is run"
else bad "status: a relative CHE_CONTAINER_CLI did not run the test's default CLI"; fi

echo "== docker-reminder.sh: commands without \"ocker\" do not start Python"
# A python3 first on PATH that leaves a marker shows whether the hook started Python.
PY_MARK="$TMP/python-started"
mkdir -p "$TMP/marking-python"
cat > "$TMP/marking-python/python3" <<EOF
#!/bin/sh
: > "$PY_MARK"
exec $(command -v python3) "\$@"
EOF
chmod +x "$TMP/marking-python/python3"
starts_python() {  # starts_python <yes|no> <command>
    local input
    rm -f "$PY_MARK"
    input=$(hook_input "$2")
    printf '%s' "$input" | PATH="$TMP/marking-python:$PATH" CHE_CONTAINER_CLI="$FAKE_CLI" bash "$HOOK" >/dev/null 2>&1
    if { [ "$1" = yes ] && [ -e "$PY_MARK" ]; } || { [ "$1" = no ] && [ ! -e "$PY_MARK" ]; }
    then ok "python started: $1 for $(label "$2")"; else bad "python started: expected $1 for $(label "$2")"; fi
}
starts_python no 'ls -la'
starts_python no 'git status && make check'
starts_python no 'open README.md'
starts_python yes 'docker run x'
starts_python yes 'grep docker README.md'
starts_python yes 'echo "a \"docker\" b"'

echo "== docker-reminder.sh: only the command field decides whether Python starts"
# starts_python_json <yes|no> <name> <JSON input>
starts_python_json() {
    rm -f "$PY_MARK"
    printf '%s' "$3" | PATH="$TMP/marking-python:$PATH" CHE_CONTAINER_CLI="$FAKE_CLI" bash "$HOOK" >/dev/null 2>&1
    if { [ "$1" = yes ] && [ -e "$PY_MARK" ]; } || { [ "$1" = no ] && [ ! -e "$PY_MARK" ]; }
    then ok "python started: $1 for $2"; else bad "python started: expected $1 for $2"; fi
}
# full_input <command> <description> — the input Claude Code sends, with a session in a docker project.
full_input() {
    python3 -c 'import json,sys; print(json.dumps({"session_id": "t", "transcript_path": "/Users/u/.claude/projects/-Users-u-docker-proj/t.jsonl", "cwd": "/Users/u/docker-proj", "hook_event_name": "PreToolUse", "tool_name": "Bash", "tool_input": {"command": sys.argv[1], "description": sys.argv[2]}}, separators=(",", ":") if len(sys.argv) > 3 else None))' "$@"
}
starts_python_json no "ls in a docker project" "$(full_input 'ls -la' 'List files')"
starts_python_json no "a description that says docker" "$(full_input 'make check' 'Build the docker image')"
starts_python_json no "compact JSON in a docker project" "$(full_input 'make check' 'Run docker build' compact)"
starts_python_json no 'a description with "command": "docker run"' "$(full_input 'ls' 'see "command": "docker run x"')"
starts_python_json no "escaped quotes and backslashes in the command" "$(full_input 'echo "a\\" "b" \\' 'docker')"
starts_python_json yes "docker in the command, docker project" "$(full_input 'docker run x' 'Run it')"
starts_python_json yes "docker after an escaped quote" "$(full_input 'echo "\"" && docker run x' 'x')"
starts_python_json yes "a JSON \\u escape anywhere" '{"cwd":"/p/docker","tool_input":{"command":"ls","description":"caf\u00e9"}}'
starts_python_json yes "two command keys" '{"cwd":"/p/docker","tool_input":{"command":"ls"},"command":"ls"}'
starts_python_json yes "a command that is not a string" '{"cwd":"/p/docker","tool_input":{"command":null}}'
starts_python_json yes "input over 2 KiB" "$(full_input "$(printf '%02100d' 0)" 'x')"
# bash 3.2 (macOS) is very slow at replacing text in a long string: with a higher limit a 5 KB
# script written in a docker project took seconds. Every size must end well before the hook's
# timeout (5 s in hooks.json).
ends_in_time() {
    local took
    took=$(CHE_CONTAINER_CLI="$FAKE_CLI" python3 -c '
import json, subprocess, sys
command = sys.argv[2] * (int(sys.argv[3]) // len(sys.argv[2]))
data = json.dumps({"cwd": "/p/docker", "tool_input": {"command": command}})
try:
    print("exit", subprocess.run(["bash", sys.argv[1]], input=data, capture_output=True, text=True, timeout=5).returncode)
except subprocess.TimeoutExpired:
    print("no end in 5 s")' "$HOOK" "$1" "$2")
    if [ "$took" = "exit 0" ]; then ok "ends in time: $2 characters of $(label "$1")"; else bad "ends in time: $2 characters of $(label "$1") ($took)"; fi
}
for size in 800 1800 5000 20000 60000; do
    ends_in_time '"' "$size"
    ends_in_time '\' "$size"
    ends_in_time '    print("value", data["name"])
' "$size"
done
# And the reminders still come with the full input.
for cmd in 'docker run x' 'echo "a \"b\"" && docker run x' 'echo \\; docker build .'; do
    OUT=$(full_input "$cmd" 'docker' | CHE_CONTAINER_CLI="$FAKE_CLI" bash "$HOOK" 2>/dev/null); RC=$?
    if [ "$RC" -eq 0 ] && printf '%s' "$OUT" | grep -qF container_run; then ok "full input reminds: $(label "$cmd")"; else bad "full input: $(label "$cmd") (exit $RC, output: ${OUT:-<none>})"; fi
done
OUT=$(full_input 'grep -r docker .' 'docker' | CHE_CONTAINER_CLI="$FAKE_CLI" bash "$HOOK" 2>/dev/null); RC=$?
if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then ok "full input silent: grep -r docker ."; else bad "full input: grep -r docker . (exit $RC, output: $OUT)"; fi
# JSON may escape any character; Python decodes it before looking.
OUT=$(printf '%s' '{"tool_input":{"command":"\u0064ocker run x"}}' | CHE_CONTAINER_CLI="$FAKE_CLI" bash "$HOOK" 2>/dev/null); RC=$?
if [ "$RC" -eq 0 ] && printf '%s' "$OUT" | grep -qF container_run; then ok "a JSON \\u escape still reminds"; else bad "a JSON \\u escape (exit $RC, output: ${OUT:-<none>})"; fi

echo "== docker-reminder.sh: never blocks when its Python fails"
# Exit 2 from a PreToolUse hook blocks the tool call, so the hook must end with exit 0 whatever
# Python does.
for py_exit in 'exit 2' 'exit 1' 'kill -9 $$'; do
    mkdir -p "$TMP/failing-python"
    printf '#!/bin/sh\n%s\n' "$py_exit" > "$TMP/failing-python/python3"
    chmod +x "$TMP/failing-python/python3"
    OUT=$(printf '%s' "$(hook_input 'docker run x')" | PATH="$TMP/failing-python:$PATH" CHE_CONTAINER_CLI="$FAKE_CLI" bash "$HOOK" 2>/dev/null); RC=$?
    if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then ok "python3 that does '$py_exit': exit 0, silent"; else bad "python3 that does '$py_exit': exit $RC (output: ${OUT:-<none>})"; fi
done

echo "== docker-reminder.sh: bad input"
if [ -f "$HOOK" ]; then
    OUT=$(printf 'not json' | CHE_CONTAINER_CLI="$FAKE_CLI" bash "$HOOK" 2>&1); RC=$?
    if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then ok "unreadable input: silent, exit 0"; else bad "unreadable input (exit $RC, output: $OUT)"; fi
    OUT=$(printf '{"tool_name":"Bash","tool_input":{}}' | CHE_CONTAINER_CLI="$FAKE_CLI" bash "$HOOK" 2>&1); RC=$?
    if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then ok "no command field: silent, exit 0"; else bad "no command field (exit $RC, output: $OUT)"; fi
    OUT=$(printf '{"tool_input":{"command":"docker run \\"x"}}' | CHE_CONTAINER_CLI="$FAKE_CLI" bash "$HOOK" 2>&1); RC=$?
    if [ "$RC" -eq 0 ] && printf '%s' "$OUT" | grep -qF container_run; then ok "unbalanced quote: still reminds"; else bad "unbalanced quote (exit $RC, output: $OUT)"; fi
else
    bad "hook missing: $HOOK"
fi

echo "== registration"
if [ -x "$HOOK" ]; then ok "docker-reminder.sh is executable"; else bad "docker-reminder.sh is not executable"; fi
if python3 -c '
import json, sys
hooks = json.load(open(sys.argv[1]))["hooks"]
entries = hooks.get("PreToolUse", [])
assert any(e.get("matcher") == "Bash" and any(h.get("command", "").endswith("/hooks/docker-reminder.sh") for h in e.get("hooks", [])) for e in entries)
assert any(h.get("command", "").endswith("/hooks/check-mcp.sh") for e in hooks["SessionStart"] for h in e["hooks"])
' "$HOOKS_JSON" 2>/dev/null; then ok "hooks.json registers PreToolUse (Bash) → docker-reminder.sh, keeps SessionStart"
else bad "hooks.json does not register docker-reminder.sh under PreToolUse with matcher Bash"; fi

echo "== check-mcp.sh (SessionStart)"
OUT=$(HOME="$TMP/home" CHE_CONTAINER_CLI="$FAKE_CLI" bash "$STATUS_HOOK" 2>/dev/null)
if printf '%s' "$OUT" | grep -qF "container service running"; then ok "status: fake CLI reports running"; else bad "status: fake CLI not used (output: $OUT)"; fi
if printf '%s' "$OUT" | grep -F "container_run" | grep -qF "Docker Desktop"; then ok "status: CLI present → container_run / not Docker Desktop line"
else bad "status: no container_run / Docker Desktop line when the CLI is present (output: $OUT)"; fi
OUT=$(HOME="$TMP/home" CHE_CONTAINER_CLI="$MISSING_CLI" bash "$STATUS_HOOK" 2>/dev/null)
if printf '%s' "$OUT" | grep -qF "Docker Desktop"; then bad "status: Docker Desktop line printed without the CLI (output: $OUT)"
else ok "status: CLI missing → no container_run line"; fi

echo "== hooks run isolated from the working directory"
# The hooks run in the session's directory. Files there (and PYTHON* variables, and the user's
# site-packages) must not change what the hooks' Python does. Each planted module leaves a marker.
MARKER="$TMP/planted-ran"
plant() { mkdir -p "$(dirname "$1")"; printf 'open(%s, "w").close()\n' "\"$MARKER\"" > "$1"; }
REMIND_INPUT='{"tool_name":"Bash","tool_input":{"command":"docker run x"}}'
OTHER_INPUT='{"tool_name":"Bash","tool_input":{"command":"ls"}}'

# isolated <name> <dir to run in> [VAR=value…] — the reminder hook neither runs the planted module
# nor loses its reminder.
isolated() {
    local name="$1" dir="$2" out
    shift 2
    rm -f "$MARKER"
    printf '%s' "$OTHER_INPUT" | (cd "$dir" && env CHE_CONTAINER_CLI="$FAKE_CLI" "$@" bash "$HOOK") >/dev/null 2>&1
    out=$(printf '%s' "$REMIND_INPUT" | (cd "$dir" && env CHE_CONTAINER_CLI="$FAKE_CLI" "$@" bash "$HOOK") 2>/dev/null)
    if [ -e "$MARKER" ]; then bad "docker-reminder.sh ran a planted module: $name"
    elif ! printf '%s' "$out" | grep -qF container_run; then bad "docker-reminder.sh lost its reminder: $name"
    else ok "docker-reminder.sh unaffected by $name"; fi
}
for module in json re shlex; do
    plant "$TMP/cwd-$module/$module.py"
    isolated "$module.py in the working directory" "$TMP/cwd-$module"
done
isolated "PYTHONPATH" "$TMP/home" PYTHONPATH="$TMP/cwd-json"
# Reading the config file runs Python too.
rm -f "$MARKER"
OUT=$(printf '%s' "$REMIND_INPUT" | (cd "$TMP/cwd-json" && env -u CHE_CONTAINER_CLI -u CHE_CONTAINER_MCP_HOME HOME="$CFG_HOME" bash "$HOOK") 2>/dev/null)
if [ -e "$MARKER" ]; then bad "reading the config ran a planted module: json.py in the working directory"
elif ! printf '%s' "$OUT" | grep -qF "$ELSEWHERE_CLI"; then bad "reading the config lost container_path (output: $OUT)"
else ok "reading the config unaffected by json.py in the working directory"; fi
USER_SITE=$(env -u PYTHONUSERBASE HOME="$TMP/user-home" python3 -m site --user-site)
case "$USER_SITE" in
    "$TMP"/*) plant "$USER_SITE/usercustomize.py"
              isolated "a user site-packages" "$TMP/home" HOME="$TMP/user-home" ;;
    *)        bad "user site is not below the temporary home: $USER_SITE" ;;
esac

rm -f "$MARKER"
OUT=$(cd "$TMP/cwd-json" && HOME="$TMP/home" CHE_CONTAINER_CLI="$FAKE_CLI" bash "$STATUS_HOOK" 2>/dev/null)
if [ -e "$MARKER" ]; then bad "check-mcp.sh ran a planted module: json.py in the working directory"
elif ! printf '%s' "$OUT" | grep -qF "container service running"; then bad "check-mcp.sh lost the service status (output: $OUT)"
else ok "check-mcp.sh unaffected by json.py in the working directory"; fi

echo "== container-jobs skill description"
DESC=$(sed -n 's/^description: //p' "$SKILL")
for phrase in 'docker run' 'CI parity' 'swift:6.0.3-noble'; do
    if printf '%s' "$DESC" | grep -qF -- "$phrase"; then ok "description mentions '$phrase'"; else bad "description lacks '$phrase'"; fi
done
if grep -qF -- '-v <repo>:/src:ro' "$SKILL" && grep -qF 'source_dir' "$SKILL"; then ok "skill maps docker run -v … :/src:ro to source_dir"
else bad "skill has no docker run → container_run mapping"; fi
# The mapping table: rows that start with "| `<docker option>".
table_row() { grep -F -- "| \`$1" "$SKILL"; }
if table_row '-v <repo>:/src`' | grep -qF 'source_writable: true'; then ok "skill: -v without :ro → source_writable: true"
else bad "skill: no row for -v without :ro → source_writable"; fi
if table_row "sh -c" | grep -qF '["sh", "-c"' && ! table_row "sh -c" | grep -qF '["bash", "-c"'; then ok "skill: sh -c stays sh"
else bad "skill: sh -c is not kept as sh"; fi
if table_row "bash -c" | grep -qF '["bash", "-c"'; then ok "skill: bash -c stays bash"; else bad "skill: no bash -c row"; fi
# container_run cannot choose an architecture, and platform does nothing for a local image.
PLATFORM_ROW=$(table_row '--platform')
case "$PLATFORM_ROW" in *"pulls that variant"*) bad "skill: --platform row says it pulls that variant" ;; *) ok "skill: --platform row does not promise that variant" ;; esac
case "$PLATFORM_ROW" in *"cannot choose an architecture"*"already local"*"no effect"*"uname -m"*"tell the user"*) ok "skill: --platform row says to check uname -m"
    ;; *) bad "skill: --platform row lacks: cannot choose, no effect when local, uname -m, tell the user ($PLATFORM_ROW)" ;; esac
if grep -F 'docker build' "$SKILL" | grep -F '`container build`' | grep -F '`container exec`' | grep -qF 'Compose has no equivalent'
then ok "skill: build and exec name container build and container exec"; else bad "skill: no container build / container exec for docker build / exec"; fi
for option in '--platform' '-p ' '--network' '-d`'; do
    name=$(printf '%s' "$option" | tr -d '` ')
    if table_row "$option" >/dev/null; then ok "skill explains docker run $name"; else bad "skill does not explain docker run $name"; fi
done

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
