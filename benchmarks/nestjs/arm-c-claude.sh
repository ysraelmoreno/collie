#!/bin/sh
# arm-c-claude.sh <model> <promptFile> <evidenceDir> [claude args...]
#
# Arm C's terminal program: a plain `claude`, with no Collie in reach. run.sh starts it as `--preset custom --command "sh
# arm-c-claude.sh ..."`, never as a claude preset: the daemon wires every terminal whose program is claude with Collie's
# --settings (SessionStart, prompt, tool and Stop hooks), its MCP server and its rules, and puts its own bin dir first in PATH.
# Here the program is `sh`, so none of that is added. Then this script removes what the daemon still hands every terminal:
# the COLLIE_* variables and any PATH directory holding `collie`. Evidence goes to <evidenceDir> before claude starts; if
# `collie` still resolves, nothing starts (exit 3). The prompt is claude's argument, so no daemon prompt delivery is involved.
# The prompt comes after `--`: --allowedTools takes a list, and without the `--` the prompt would be read as one more tool name.
# The owner's flags (NEST_C_CLAUDE_ARGS) reach claude as separate words; the autonomy the hook-answered arms A and B have, with no
# dangerous-mode dialog nobody answers: NEST_C_CLAUDE_ARGS="--permission-mode acceptEdits --allowedTools Bash Edit Write Read Glob Grep"
# No MCP server of any kind is loaded (--strict-mcp-config, empty list): a user-scope collie server would otherwise come along.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
. "$here/nest-lib.sh"
[ $# -ge 3 ] || { echo "usage: arm-c-claude.sh <model> <promptFile> <evidenceDir> [claude args...]" >&2; exit 2; }
model=$1 prompt=$2 ev=$3; shift 3
[ -f "$prompt" ] || { echo "arm-c-claude.sh: no prompt file $prompt" >&2; exit 2; }
mkdir -p "$ev"
unset_collie_env
PATH=$(scrub_path "$PATH"); export PATH
{ command -v collie || echo "collie: not found"; } >"$ev/collie-resolves.txt" 2>&1
env | grep -i '^[^=]*collie' | sed 's/=.*/=<set>/' >"$ev/env-collie.txt" || echo none >"$ev/env-collie.txt"
[ -s "$ev/env-collie.txt" ] || echo none >"$ev/env-collie.txt"
if command -v collie >/dev/null 2>&1; then echo "arm-c-claude.sh: collie still resolves ($(command -v collie))" >&2; exit 3; fi
if [ "$(cat "$ev/env-collie.txt")" != none ]; then echo "arm-c-claude.sh: COLLIE variables remain" >&2; exit 3; fi
{ printf 'claude --model %s --strict-mcp-config --mcp-config {"mcpServers":{}}' "$model"; printf ' %s' "$@"; printf ' -- <prompt: %s bytes>\n' "$(wc -c <"$prompt" | tr -d ' ')"; } >"$ev/claude-argv.txt"
echo "no --settings, --plugin-dir or --append-system-prompt-file: no Collie hook, rule or orientation is passed to this claude" >"$ev/session-start-context.txt"
exec claude --model "$model" --strict-mcp-config --mcp-config '{"mcpServers":{}}' "$@" -- "$(cat "$prompt")"
