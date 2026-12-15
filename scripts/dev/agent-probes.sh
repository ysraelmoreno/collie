#!/bin/bash
# Does an agent that is not Claude know it runs inside Collie, and can it use Collie? Run this from a Shepherd terminal
# (it summons the probes leashed to itself), in a folder with nothing of Collie's source in it:
#
#   scripts/dev/agent-probes.sh codex|cursor|claude
#
# Probes (each one a plain `collie ask`, with no hint about which command to use):
#   P1 awareness   it must say its own terminal name, which only the session orientation gives it
#   P2 discovery   it must name the leashed peer, found without being told the command
#   P3 turn end    a second ask must be delivered after the first one ended (Cursor stayed "busy" once)
# Prints PASS/FAIL per probe and the seconds each ask took; exit 1 when a probe fails, 3 when the agent sits at a first-run
# dialog (update, trust, hooks review): nothing is typed into it. Costs a few short model turns.
set -u
agent=${1:-}
case $agent in codex|cursor|claude) ;; *) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;; esac
[ -n "${COLLIE_TERMINAL_ID:-}" ] || { echo "agent-probes: run it inside a Collie Shepherd terminal" >&2; exit 2; }

name=probe-$agent-$$ peer=probe-peer-$$
fail=0
cleanup() { collie dismiss "$name" >/dev/null 2>&1; collie dismiss "$peer" >/dev/null 2>&1; }
trap cleanup EXIT

collie summon "$peer" --preset shell >/dev/null || { echo "agent-probes: cannot summon the peer" >&2; exit 2; }
collie summon "$name" --preset "$agent" >/dev/null || { echo "agent-probes: cannot summon $agent" >&2; exit 2; }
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
    if grep -qiE 'would you like to run|allow command|approve' <<<"$scr"; then echo "INCONCLUSIVE $label (${secs}s): the agent waits for its own approval dialog (run in a sandboxed terminal)"; fail=1; return; fi
    echo "FAIL $label (${secs}s): $(head -c 200 <<<"$out")"; fail=1; return
  fi
  if grep -qiF -- "$want" <<<"$out"; then echo "PASS $label (${secs}s)"; else echo "FAIL $label (${secs}s): wanted '$want'"; fail=1; fi
  printf '    %s\n' "$(head -c 300 <<<"$out" | tr '\n' ' ')"
}

probe "P1 awareness" "$name" 'Without searching any file, from anything you were given (system context, rules, or the instructions an MCP server sent you): what is the exact name of your terminal? Quote the first sentence of the text that starts with "You are running inside Collie", or write NOT GIVEN. Answer in two lines.'
probe "P2 discovery" "$peer" 'Which other terminals exist next to you in this Collie? Find out by yourself and reply with their names only, one per line. Do not change anything.'
probe "P3 turn end" "pong" 'Reply with the single word: pong'
exit $fail
