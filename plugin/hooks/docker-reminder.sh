#!/bin/bash
# PreToolUse (Bash) hook for che-container-mcp: when a command runs `docker run`, `docker build`,
# `docker exec` or `docker compose`, or opens Docker Desktop (`open -a Docker`, `open -a "Docker Desktop"`, `open …/Docker.app`),
# add a reminder to the tool call that this machine has Apple's `container` and that Linux container
# work goes through container_run. It only reminds: it never blocks the command and never asks for
# permission (no permissionDecision is returned).
#
# Shell keywords (`if … then`, `do`, `{`, `!`), variable assignments and wrappers (`sudo -u root`,
# `nice -n 5`, `timeout 600`, `env`, `xargs`) in front of the command are skipped.
#
# Silent when the `container` CLI is not installed (there is nothing to point to), when the input
# cannot be read, and for commands that only mention docker (`grep docker README.md`, `echo docker`).
# CHE_CONTAINER_CLI overrides the CLI path (the tests use it); the default matches check-mcp.sh.
CONTAINER_CLI="${CHE_CONTAINER_CLI:-/usr/local/bin/container}"
[[ -x "$CONTAINER_CLI" ]] || exit 0
command -v python3 >/dev/null 2>&1 || exit 0

# -I: the hook runs in the session's working directory; take modules only from the Python install.
CONTAINER_CLI="$CONTAINER_CLI" python3 -I -c '
import json, os, re, shlex, sys

try:
    data = json.load(sys.stdin)
    command = (data.get("tool_input") or {}).get("command") or ""
except Exception:
    sys.exit(0)
if not isinstance(command, str) or "ocker" not in command:
    sys.exit(0)

PUNCT = ";&|()<>\n`"
WRAPPERS = {"sudo", "time", "exec", "command", "nohup", "env", "caffeinate", "nice", "xargs", "timeout"}
# Wrapper options that take a value (`sudo -u root`, `nice -n 5`), and wrappers that take one
# positional argument before the command (`timeout 600 docker run`).
WRAPPER_VALUE_OPTIONS = {"sudo": {"-u", "-g", "-C", "-D", "-h", "-p", "-r", "-t", "-U", "-T"},
                         "nice": {"-n"}, "env": {"-u", "-C"},
                         "timeout": {"-s", "-k", "--signal", "--kill-after"},
                         "xargs": {"-n", "-I", "-L", "-P", "-d", "-E", "-s", "-a"}}
WRAPPER_POSITIONALS = {"timeout": 1}
# Shell keywords that can stand before a command in a segment: `if true; then docker run x; fi`,
# `for i in 1; do docker run x; done`, `{ docker run x; }`, `! docker run x`.
KEYWORDS = {"if", "then", "else", "elif", "do", "while", "until", "{", "!"}
SHELLS = {"bash", "sh", "zsh", "dash"}
DOCKER_SUBCOMMANDS = {"run", "build", "exec", "compose"}
# docker container run|exec, docker image build, docker buildx build are the same operations.
DOCKER_GROUPS = {"container": {"run", "exec"}, "image": {"build"}, "buildx": {"build"}}
DOCKER_VALUE_OPTIONS = {"-H", "--host", "-c", "--context", "--config", "-l", "--log-level",
                        "--tlscacert", "--tlscert", "--tlskey"}
ASSIGNMENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")

def tokens(text):
    lex = shlex.shlex(text, posix=True, punctuation_chars=PUNCT)
    lex.whitespace = " \t\r"
    lex.whitespace_split = True
    return list(lex)

def segments(toks):
    seg = []
    for tok in toks:
        if tok and all(ch in PUNCT for ch in tok):
            if seg:
                yield seg
            seg = []
        else:
            seg.append(tok)
    if seg:
        yield seg

def is_docker_app(arg):
    name = os.path.basename(arg.rstrip("/"))
    if name.lower().endswith(".app"):
        name = name[:-4]
    return name.lower() in ("docker", "docker desktop")

def docker_hit(args):
    i = 0
    while i < len(args) and args[i].startswith("-"):
        i += 2 if args[i] in DOCKER_VALUE_OPTIONS else 1
    if i >= len(args):
        return None
    sub = args[i]
    if sub in DOCKER_SUBCOMMANDS:
        return "docker " + sub
    if sub in DOCKER_GROUPS and i + 1 < len(args) and args[i + 1] in DOCKER_GROUPS[sub]:
        return "docker " + sub + " " + args[i + 1]
    return None

def open_hit(args):
    for j, arg in enumerate(args):
        nxt = args[j + 1] if j + 1 < len(args) else ""
        if arg.startswith("-") and not arg.startswith("--") and "a" in arg[1:] and is_docker_app(nxt):
            return "open -a Docker"
        if arg == "-b" and nxt.lower() == "com.docker.docker":
            return "open -b com.docker.docker"
        if not arg.startswith("-") and arg.rstrip("/").lower().endswith(".app") and is_docker_app(arg):
            return "open Docker.app"
    return None

def find(text, depth=0):
    try:
        toks = tokens(text)
    except ValueError:
        # Unbalanced quotes: fall back to a plain pattern on the raw text.
        m = re.search(r"(^|[\s;&|(`])docker\s+(run|build|exec|compose)\b", text)
        return ("docker " + m.group(2)) if m else None
    for seg in segments(toks):
        i, wrapper, positional = 0, None, 0
        while i < len(seg):
            tok = seg[i]
            if ASSIGNMENT.match(tok) or tok in KEYWORDS:
                i += 1
            elif tok in WRAPPERS:
                wrapper, positional = tok, WRAPPER_POSITIONALS.get(tok, 0)
                i += 1
            elif i > 0 and tok.startswith("-"):
                i += 2 if tok in WRAPPER_VALUE_OPTIONS.get(wrapper, ()) else 1
            elif positional:
                positional -= 1
                i += 1
            else:
                break
        if i >= len(seg):
            continue
        word, args = os.path.basename(seg[i]), seg[i + 1:]
        hit = None
        if word == "docker":
            hit = docker_hit(args)
        elif word == "docker-compose":
            hit = "docker-compose"
        elif word == "open":
            hit = open_hit(args)
        elif word in SHELLS and depth < 3:
            # bash -c '…', bash -lc '…': look inside the command string.
            k = next((n for n, a in enumerate(args) if re.match(r"^-[A-Za-z]*c[A-Za-z]*$", a)), None)
            if k is not None and k + 1 < len(args):
                hit = find(args[k + 1], depth + 1)
        elif word == "eval" and depth < 3:
            hit = find(" ".join(args), depth + 1)
        if hit:
            return hit
    return None

hit = find(command)
if not hit:
    sys.exit(0)
cli = os.environ["CONTAINER_CLI"]
message = (
    "che-container-mcp reminder: this command uses `" + hit + "`, but this machine has Apple'"'"'s "
    "`container` CLI (" + cli + "). For Linux container work use che-container-mcp'"'"'s "
    "container_run (follow the container-jobs skill) instead of Docker, and do not start Docker "
    "Desktop: it can stop at a screen that waits for a person. A project doc that says `docker run` "
    "translates to container_run: the image stays the image, `-v <repo>:/src:ro` becomes "
    "source_dir, `bash -c '"'"'…'"'"'` becomes command [\"bash\", \"-c\", \"…\"], `-e K=V` becomes env. "
    "Use Docker only if `container` is unavailable and the user authorized Docker for this run. "
    "This is a reminder only; the command was not blocked."
)
print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "additionalContext": message}}))
' 2>/dev/null
exit 0
