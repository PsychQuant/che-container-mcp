#!/bin/bash
# PreToolUse (Bash) hook for che-container-mcp: when a command runs `docker run`, `docker build`,
# `docker exec` or `docker compose`, or opens Docker Desktop (`open -a Docker`, `open -a "Docker Desktop"`,
# `open …/Docker.app`, `open -b com.docker.docker`, `docker desktop start|restart`, or `osascript`
# that tells, launches, activates or runs the application Docker / Docker Desktop), add a reminder
# to the tool call that this machine has Apple's `container`. The reminder depends on the command:
# `docker run` (and `docker container run`) points to container_run; build, exec and compose, which
# the plugin's tools cannot do, say so and that Docker needs the user's authorization; opening
# Docker Desktop says not to. It only reminds: it never blocks the command and never asks for
# permission (no permissionDecision is returned). Claude Code hands the reminder to the model with
# the command's result, so it arrives after the command has already run.
#
# Shell keywords (`if … then`, `do`, `{`, `!`), variable assignments and wrappers (`sudo -u root`,
# `nice -n 5`, `timeout 600`, `env`, `xargs`) in front of the command are skipped.
#
# The command text is read the way a shell reads it: quotes, comments, line continuations, and
# $(…) or backticks inside double quotes. Here-document lines count as commands too (they may be a
# script), except in a double-quoted $(…), where they are text (`git commit -m "$(cat <<EOF …)"`).
#
# Silent when the `container` CLI is not installed (there is nothing to point to), when the input
# cannot be read, and for commands that only mention docker (`grep docker README.md`, `echo docker`).
# The CLI is the one the MCP server uses: CHE_CONTAINER_CLI (the tests use it), else `container_path`
# from the server's config.json, else /usr/local/bin/container (container-cli.sh, shared with check-mcp.sh).
#
# Every Bash call runs this hook, so input without "ocker" (every form it reminds about contains
# it) ends here in bash, without starting Python. Input with a JSON \u escape goes on to Python,
# which decodes it before looking.
INPUT=$(cat)
case "$INPUT" in
    *ocker*|*'\u'*) ;;
    *) exit 0 ;;
esac
. "$(dirname "${BASH_SOURCE[0]}")/container-cli.sh" 2>/dev/null || exit 0
resolve_container_cli
container_cli_usable || exit 0
command -v python3 >/dev/null 2>&1 || exit 0

# -I: the hook runs in the session's working directory; take modules only from the Python install.
printf '%s' "$INPUT" | CONTAINER_CLI="$CONTAINER_CLI" python3 -I -c '
import json, os, re, sys

try:
    data = json.load(sys.stdin)
    command = (data.get("tool_input") or {}).get("command") or ""
except Exception:
    sys.exit(0)
if not isinstance(command, str) or "ocker" not in command:
    sys.exit(0)

PUNCT = ";&|()<>\n`"
QUOTE = "\x27"
HEREDOC = re.compile(r"(?<!<)<<(-?)[ \t]*((?:[^\s;&|()<>\"\x27\\]|\\.|\"[^\"\n]*\"|\x27[^\x27\n]*\x27)+)")
PLAIN = re.compile(r"[^;&|()<>\n`\\\"\x27 \t\r]+")
PLAIN_QUOTED = re.compile(r"[^\"\\$`]+")
BACKTICKS = re.compile(r"`((?:[^`\\]|\\.)*)`", re.S)
# For text whose quotes are not balanced.
RAW_DOCKER = re.compile(r"(?:^|[\s;&|(`])docker\s+(run|build|exec|compose|desktop\s+(?:start|restart))\b")
RAW_OSASCRIPT = re.compile(r"(?:^|[\s;&|(`])osascript\b")
RAW_OPEN = re.compile(r"(?:^|[\s;&|(`])open\s+(?:-\S+\s+)*?(?:"
                      r"-[A-Za-z]*a\s+[\"\x27]?(?:[^\s;&|]*/)?(?i:docker)(?![\w-])|"
                      r"-b\s+[\"\x27]?(?i:com\.docker\.docker)\b|"
                      r"[\"\x27]?(?:[^\s;&|]*/)?(?i:docker(?:\\?\sdesktop)?\.app)\b)")
# AppleScript or JavaScript that starts Docker Desktop: tell / launch / activate / run application
# "Docker" (or "Docker Desktop", or id "com.docker.docker"), Application("Docker") in JXA.
# `tell application "Docker" to quit` does not start it.
OSA_DOCKER = re.compile(r"(?i)(?:\b(?:tell|launch|activate|run|open)\s+(?:the\s+)?application\s+(?:id\s+)?"
                        r"|\bApplication\s*\(\s*)[\"\x27](?:docker(?:\s+desktop)?|com\.docker\.docker)[\"\x27]"
                        r"(?!\s+to\s+quit\b)")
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
# docker desktop start|restart opens Docker Desktop.
DOCKER_GROUPS = {"container": {"run", "exec"}, "image": {"build"}, "buildx": {"build"},
                 "desktop": {"start", "restart"}}
DOCKER_VALUE_OPTIONS = {"-H", "--host", "-c", "--context", "--config", "-l", "--log-level",
                        "--tlscacert", "--tlscert", "--tlskey"}
ASSIGNMENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")

def scan(text, i=0, nested=False):
    """Read shell text from i up to its end, or, when nested, up to the ")" that closes a $(…).
    Returns the commands (lists of words, without quotes), the bodies of the here-documents, and
    the index where it stopped. Raises ValueError when a quote or the $(…) is not closed.
    Every character of PUNCT ends a command, so unquoted (…), $(…) and backticks need no more."""
    segs, seg, word, bodies, heredocs, parens = [], [], None, [], [], 0
    while i < len(text):
        ch = text[i]
        if ch == "\\":
            if text[i + 1:i + 2] != "\n":  # before a newline it continues the line
                word = (word or "") + text[i + 1:i + 2]
            i += 2
        elif ch == QUOTE:
            end = text.index(QUOTE, i + 1)
            word = (word or "") + text[i + 1:end]
            i = end + 1
        elif ch == "\"":
            part, inner, i = double_quoted(text, i + 1)
            word = (word or "") + part
            segs += inner
        elif ch == "#" and word is None and text[i - 1:i] not in (")", "`"):
            # A comment, up to but not including the newline. Inside a word, and after the end of
            # a $(…) or backticks, "#" is an ordinary character.
            end = text.find("\n", i)
            i = len(text) if end < 0 else end
        elif PLAIN.match(text, i):
            end = PLAIN.match(text, i).end()
            word = (word or "") + text[i:end]
            i = end
        else:  # a blank or a character of PUNCT
            if word is not None:
                seg.append(word)
                word = None
            if ch in PUNCT and seg:
                segs.append(seg)
                seg = []
            if ch == "\n" and heredocs:
                # The bodies start on this line. Without its end line, "<<" was something else.
                for dash, delimiter in heredocs:
                    m = re.compile("^" + ("\t*" if dash else "") + re.escape(delimiter) + r"(?=\)|$)",
                                   re.M).search(text, i + 1)
                    if m:
                        bodies.append(text[i + 1:m.start()])
                        i = m.end()
                heredocs = []
                continue
            if ch == "(":
                parens += 1
            elif ch == ")":
                if nested and parens == 0:
                    return segs, bodies, i + 1
                parens -= 1
            elif HEREDOC.match(text, i):
                dash, delimiter = HEREDOC.match(text, i).groups()
                heredocs.append((dash, re.sub(r"[\"\x27\\]", "", delimiter)))
                i += 1
            i += 1
    if nested:
        raise ValueError("unclosed $(")
    if word is not None:
        seg.append(word)
    if seg:
        segs.append(seg)
    return segs, bodies, i

def double_quoted(text, i):
    """Read a double-quoted string from i, just after its opening quote. Returns its text, the
    commands of the $(…) and backticks in it, and the index after its closing quote.
    Here-documents in those are left out: they are text for another program, as in
    git commit -m "$(cat <<EOF …)"."""
    out, segs = "", []
    while text[i:i + 1] != "\"":
        if i >= len(text):
            raise ValueError("unclosed double quote")
        ch, plain = text[i], PLAIN_QUOTED.match(text, i)
        if ch == "\\":
            following = text[i + 1:i + 2]
            if following in ("$", "`", "\"", "\\"):
                out += following
            elif following != "\n":
                out += ch + following
            i += 2
            continue
        if plain:
            end = plain.end()
        elif text.startswith("$(", i):
            inner, _, end = scan(text, i + 2, nested=True)
            segs += inner
        elif ch == "`":
            m = BACKTICKS.match(text, i)
            if not m:
                raise ValueError("unclosed backtick")
            segs += scan(re.sub(r"\\([$`\\\"])", r"\1", m.group(1)))[0]
            end = m.end()
        else:
            end = i + 1
        out += text[i:end]
        i = end
    return out, segs, i + 1

def commands(text):
    """The commands in shell text, as lists of words."""
    try:
        segs, bodies, _ = scan(text)
    except (ValueError, RecursionError):
        # Unbalanced quotes: fall back to a plain pattern on the raw text.
        m = RAW_DOCKER.search(text)
        if m:
            return [["docker"] + m.group(1).split()]
        if RAW_OSASCRIPT.search(text):
            m = OSA_DOCKER.search(text)
            if m:
                return [["osascript", "-e", m.group(0)]]
        return [["open", "-a", "Docker"]] if RAW_OPEN.search(text) else []
    for body in bodies:
        # Here-document lines may be a script that this command writes or runs.
        segs += commands(body)
    return segs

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

def osascript_hit(args):
    scripts = [args[j + 1] for j, arg in enumerate(args[:-1]) if arg == "-e"]
    return "osascript (Docker Desktop)" if OSA_DOCKER.search("\n".join(scripts)) else None

def find(text, depth=0):
    for seg in commands(text):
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
        elif word == "osascript":
            hit = osascript_hit(args)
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
# Every reminder keeps these two sentences.
NO_DESKTOP = "Do not start Docker Desktop: it can stop at a screen that waits for a person. "
if hit in ("docker run", "docker container run"):
    advice = (
        "For Linux container work use che-container-mcp'"'"'s container_run (follow the container-jobs "
        "skill) instead of Docker. " + NO_DESKTOP +
        "A project doc that says `docker run` translates to container_run: the image stays the image, "
        "`-v <repo>:/src:ro` becomes source_dir (without `:ro`, add source_writable: true), "
        "`bash -c '"'"'…'"'"'` becomes command [\"bash\", \"-c\", \"…\"] and `sh -c '"'"'…'"'"'` becomes "
        "[\"sh\", \"-c\", \"…\"] (keep the shell the line uses), `-e K=V` becomes env; the skill lists "
        "the other options. Use Docker only if `container` is unavailable and the user authorized "
        "Docker for this run. ")
elif hit.startswith(("open", "osascript", "docker desktop")):
    advice = (
        NO_DESKTOP + "For Linux container work use che-container-mcp'"'"'s container_run (follow the "
        "container-jobs skill). Use Docker only if `container` is unavailable and the user authorized "
        "Docker for this run. ")
else:
    # build, exec, compose: no che-container-mcp tool does these.
    advice = (
        "che-container-mcp'"'"'s tools cannot do this: container_run starts one command in a new "
        "container, and no tool builds an image, runs a command in a running container or runs "
        "compose. " + NO_DESKTOP + "Tell the user what this step needs, and use Docker only if the "
        "user authorized Docker for this run. ")
message = (
    "che-container-mcp reminder: this command uses `" + hit + "`, but this machine has Apple'"'"'s "
    "`container` CLI (" + cli + "). " + advice +
    "This is a reminder only; the command was not blocked."
)
print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "additionalContext": message}}))
' 2>/dev/null
exit 0
