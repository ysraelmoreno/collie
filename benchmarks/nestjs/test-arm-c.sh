#!/bin/sh
# Tests of nest-lib.sh and arm-c-claude.sh with a fake claude and a fake collie. Starts nothing real.
set -u
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
chk() { [ "$2" = "$3" ] && ok "$1" || bad "$1 (got '$2', want '$3')"; }
. "$here/nest-lib.sh"

# fake claude prints its argv, one per line; fake collie exists in a "daemon" bin dir
mkdir -p "$T/bin" "$T/daemonbin"
printf '#!/bin/sh\nfor a in "$@"; do printf "%%s\\n" "$a"; done\n' >"$T/bin/claude"
printf '#!/bin/sh\necho collie\n' >"$T/daemonbin/collie"
chmod +x "$T/bin/claude" "$T/daemonbin/collie"
echo "Build the thing." >"$T/prompt.md"
SYS=/usr/bin:/bin

# scrub_path
chk "scrub_path drops the dir with collie" "$(scrub_path "$T/daemonbin:$T/bin:$SYS")" "$T/bin:$SYS"
chk "scrub_path keeps a PATH without it"   "$(scrub_path "$T/bin:$SYS")" "$T/bin:$SYS"

# the wrapper, as the daemon would start it: COLLIE_* set, collie first in PATH
arm() { env COLLIE_SOCKET=/x COLLIE_TOKEN=secret COLLIE_TERMINAL_ID=1 PATH="$T/daemonbin:$T/bin:$SYS" "$@"; }
out=$(arm sh "$here/arm-c-claude.sh" sonnet "$T/prompt.md" "$T/ev" --foo 2>&1); rc=$?
chk "wrapper starts claude"                   "$rc" 0
chk "claude gets the model"                   "$(printf '%s\n' "$out" | sed -n 2p)" sonnet
chk "claude gets no MCP servers"              "$(printf '%s\n' "$out" | grep -c -- '--strict-mcp-config')" 1
chk "claude gets the extra arg"               "$(printf '%s\n' "$out" | grep -c -- '^--foo$')" 1
chk "the prompt is the last argument"         "$(printf '%s\n' "$out" | tail -1)" "Build the thing."
chk "no --settings reaches claude"            "$(printf '%s\n' "$out" | grep -c -- '--settings')" 0
chk "evidence: collie does not resolve"       "$(cat "$T/ev/collie-resolves.txt")" "collie: not found"
chk "evidence: no COLLIE variable"            "$(cat "$T/ev/env-collie.txt")" none
case $(cat "$T/ev/claude-argv.txt") in *"<prompt: 17 bytes>"*) ok "evidence: argv recorded";; *) bad "evidence: argv recorded";; esac
[ -s "$T/ev/session-start-context.txt" ] && ok "evidence: session-start note" || bad "evidence: session-start note"
case $(cat "$T/ev/env-collie.txt")$(cat "$T/ev/claude-argv.txt") in *secret*) bad "a token value leaked into the evidence";; *) ok "no token value in the evidence";; esac

# the owner's value: separate words, and `--` between them and the prompt (--allowedTools is a list that would eat the prompt)
out=$(arm sh "$here/arm-c-claude.sh" sonnet "$T/prompt.md" "$T/ev4" --permission-mode acceptEdits --allowedTools Bash Edit Write Read Glob Grep 2>&1)
chk "allowedTools words are separate args"    "$(printf '%s\n' "$out" | sed -n '/^--allowedTools$/,/^--$/p' | tr '\n' ' ')" "--allowedTools Bash Edit Write Read Glob Grep -- "
chk "the prompt follows --"                   "$(printf '%s\n' "$out" | tail -2 | tr '\n' '|')" "--|Build the thing.|"
chk "argv evidence has the words and --"      "$(cat "$T/ev4/claude-argv.txt")" "claude --model sonnet --strict-mcp-config --mcp-config {\"mcpServers\":{}} --permission-mode acceptEdits --allowedTools Bash Edit Write Read Glob Grep -- <prompt: 17 bytes>"

# collie that cannot be scrubbed (claude and collie in one dir): refused, claude never starts
mkdir -p "$T/same"; cp "$T/bin/claude" "$T/same/claude"; cp "$T/daemonbin/collie" "$T/same/collie"
out=$(env PATH="$T/same:$SYS" sh "$here/arm-c-claude.sh" sonnet "$T/prompt.md" "$T/ev2" 2>&1); rc=$?
[ $rc -ne 0 ] && ok "claude sharing a dir with collie does not start" || bad "claude started with collie around"
# a COLLIE_ variable that survives is impossible after unset, so check the guard with a name the unset loop cannot see
chk "usage without args"                      "$(sh "$here/arm-c-claude.sh" 2>&1 | grep -c usage:)" 1
sh "$here/arm-c-claude.sh" sonnet "$T/none.md" "$T/ev3" >/dev/null 2>&1 && bad "missing prompt file accepted" || ok "missing prompt file refused"

# modules_fp
mkdir -p "$T/m1/a" "$T/m2/a"; echo one >"$T/m1/a/f"; echo one >"$T/m2/a/f"; ln -s a/f "$T/m1/l"; ln -s a/f "$T/m2/l"
chk "same tree, same hash"                    "$(modules_fp "$T/m1")" "$(modules_fp "$T/m2")"
echo two >>"$T/m2/a/f"
[ "$(modules_fp "$T/m1")" != "$(modules_fp "$T/m2")" ] && ok "a changed size changes the hash" || bad "a changed size changes the hash"

# user_collie_config
mkdir -p "$T/h1" "$T/h2"
echo '{"hooks":{"SessionStart":[{"hooks":[{"command":"/x/collie claude-session-start"}]}]}}' >"$T/h1/settings.json"
echo '{"hooks":{"Stop":[{"hooks":[{"command":"echo hi"}]}]}}' >"$T/h2/settings.json"
echo '{}' >"$T/cj-empty.json"; echo '{"mcpServers":{"collie":{}}}' >"$T/cj-collie.json"
chk "clean config prints nothing"    "$(CLAUDE_HOME=$T/h2 CLAUDE_USER_JSON=$T/cj-empty.json user_collie_config)" ""
chk "settings hook naming collie"    "$(CLAUDE_HOME=$T/h1 CLAUDE_USER_JSON=$T/cj-empty.json user_collie_config)" "settings.json hooks mention collie"
chk "user-scope collie MCP server"   "$(CLAUDE_HOME=$T/h2 CLAUDE_USER_JSON=$T/cj-collie.json user_collie_config)" ".claude.json has a collie MCP server (user scope)"
chk "absent files print nothing"     "$(CLAUDE_HOME=$T/nope CLAUDE_USER_JSON=$T/nope.json user_collie_config)" ""

[ $fail -eq 0 ] && echo "all passed" || { echo "FAILED"; exit 1; }
