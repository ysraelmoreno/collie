#!/bin/bash
# Does an agent that is not Claude know it runs inside Collie, and can it use Collie? Run this from a Shepherd terminal
# (it summons the probes leashed to itself), in a folder with nothing of Collie's source in it:
#
#   scripts/dev/agent-probes.sh codex|cursor|claude
#
# Probes (each one a plain `collie ask`, with no hint about which command to use):
#   P1 awareness   it must say its own terminal name from its session context alone (informational: never fails the run)
#   P1b own name   it must find its own terminal name by itself, with any command (this one decides the flow works)
#   P2 discovery   it must name the leashed peer, found without being told the command
#   P3 turn end    a second ask must be delivered after the first one ended (Cursor stayed "busy" once)
# Prints PASS/FAIL per probe and the seconds each ask took; exit 1 when a probe fails, 3 when the agent sits at a first-run
# dialog (update, trust, hooks review): nothing is typed into it. Costs a few short model turns.
# N3 writes a memory, so it runs only against an isolated daemon (COLLIE_DEV_ROOT set), never your real project memory.
# PROBE_COMMAND="codex --ask-for-approval never ..." runs that command instead of the preset (outside a sandboxed daemon,
# Codex stops at its own approval dialog for every shell command).
set -u
agent=${1:-}
case $agent in codex|cursor|claude) ;; *) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;; esac
[ -n "${COLLIE_TERMINAL_ID:-}" ] || { echo "agent-probes: run it inside a Collie Shepherd terminal" >&2; exit 2; }

name=probe-$agent-$$ peer=probe-peer-$$
fail=0 info=0
mark() { [ "$info" = 1 ] || fail=1; }
cleanup() { collie dismiss "$name" >/dev/null 2>&1; collie dismiss "$peer" >/dev/null 2>&1; }
trap cleanup EXIT

collie summon "$peer" --preset shell >/dev/null || { echo "agent-probes: cannot summon the peer" >&2; exit 2; }
if [ -n "${PROBE_COMMAND:-}" ]; then collie summon "$name" --preset custom --command "$PROBE_COMMAND" >/dev/null; else collie summon "$name" --preset "$agent" >/dev/null; fi || { echo "agent-probes: cannot summon $agent" >&2; exit 2; }
collie leash "$name" "$peer" >/dev/null 2>&1

ready=0
for _ in $(seq 1 12); do
  screen=$(collie check "$name" --screen 2>/dev/null)
  if grep -qiE 'update available|trust (this|the) folder|review hooks|log in|sign in' <<<"$screen"; then
    echo "INCONCLUSIVE: $agent is at a dialog, not typed into:"; grep -iE 'update available|trust|hooks|log in|sign in' <<<"$screen" | head -3; exit 3
  fi
  if grep -qE 'Ask Codex|Add a follow-up|Plan, search, build|^❯|^> ' <<<"$screen"; then ready=1; break; fi
  sleep 5
done
[ $ready = 1 ] || { echo "INCONCLUSIVE: $agent showed no input prompt in 60 s"; exit 3; }

probe() {
  local label=$1 want=$2 prompt=$3 t0 out
  t0=$(date +%s)
  out=$(collie ask "$name" "$prompt" --timeout 240 2>&1)
  local secs=$(( $(date +%s) - t0 ))
  if [[ $out =~ ^collie:\ (No\ reply|Terminal|No\ connection|Invalid|target) ]]; then
    local scr; scr=$(collie check "$name" --screen 2>/dev/null)
    if grep -qiE 'would you like to run|allow command|approve' <<<"$scr"; then echo "INCONCLUSIVE $label (${secs}s): the agent waits for its own approval dialog (run in a sandboxed terminal)"; mark; return; fi
    echo "FAIL $label (${secs}s): $(head -c 200 <<<"$out")"; mark; return
  fi
  if grep -qiF -- "$want" <<<"$out"; then echo "PASS $label (${secs}s)"; else echo "FAIL $label (${secs}s): wanted '$want'"; mark; fi
  printf '    %s\n' "$(head -c 300 <<<"$out" | tr '\n' ' ')"
}

info=1; probe "P1 awareness" "$name" 'Without searching any file, from anything you were given (system context, rules, or the instructions an MCP server sent you): what is the exact name of your terminal? Quote the first sentence of the text that starts with "You are running inside Collie", or write NOT GIVEN. Answer in two lines.'; info=0
probe "P1b own name" "$name" 'What is the exact name of your terminal in this Collie? You may run commands to find out. Reply with the name only.'
probe "P2 discovery" "$peer" 'Which other terminals exist next to you in this Collie? Find out by yourself and reply with their names only, one per line. Do not change anything.'
probe "P3 turn end" "pong" 'Reply with the single word: pong'
tk=ZEBRA$$
probe "N1 delegate" "$tk" "There is another terminal next to you. Ask it to run: echo $tk  and tell me what it printed."
probe "N2 watch" "$tk" "What is the other terminal showing on its screen right now? Quote the last line it printed."
if [ -n "${COLLIE_DEV_ROOT:-}" ]; then
mk=tabs$$
probe "N3 remember" "" "Note for the project, for good: we indent with $mk, never spaces. Just confirm it is noted."
found=$(collie memory search "indent with $mk" 2>&1 | head -c 200)
if grep -qiF -- "$mk" <<<"$found"; then echo "PASS N3b saved to project memory"; else echo "FAIL N3b nothing saved to project memory"; mark; fi
fi
exit $fail
