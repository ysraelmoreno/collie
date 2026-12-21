#!/bin/sh
# run.sh <on|off> <runId> [--model haiku] [--cap-min 120] [--stall-min 15] [--briefing <file>] [--dry]
#
# One benchmark run: an isolated collied (scripts/dev/run-isolated.sh, root /tmp/collie-bench-<runId>) with the context
# brake set by the arm, a fresh repo with the briefing, a Shepherd given the briefing, a poll loop with two caps, then the
# hidden suite on the working tree and result.json. Never touches the installed Collie, /tmp/collie-dev or
# /tmp/collie-onboarding. No money in any output.
#
# Decisions the plan left open:
#  - Suite: $BENCH_PRIVATE/suite/run.sh <repoPath> <fixturesDir> (prints {checks:[...],passed,total}). BENCH_PRIVATE defaults
#    to ~/Documents/collie-bench-private. Absent suite: tolerated in --dry; in a real run the suite fields are null.
#    Fixtures given to the suite are the public ones in this directory, not the copy the agents could have edited.
#  - Results: $BENCH_PRIVATE/results/<runId>/ (result.json plus raw outputs). Never into the repo.
#  - Prompt: the briefing file, untouched, plus two final lines: create BENCH_DONE in the repo root, and "When you delegate,
#    start helpers with collie summon <name> --model <model>" (the same --model as the Shepherd's, so helpers do not fall
#    back to claude's costlier default; neutral, identical in both arms; not in briefing.md nor the seed commit).
#    --briefing <file> picks another one (a regular file; default briefing.md here, e.g. a one-line brief for a smoke run).
#    The seed commit holds the chosen file as briefing.md, so workers can read it; contract.md and fixtures/ are seeded too.
#    --dry prints the prompt length in bytes (what is sent, without the trailing newline) and the two appended lines.
#  - Arm off: COLLIE_CONTEXT=off in collied's environment (run-isolated.sh keeps that variable). Arm on: it is unset.
#  - The suite is copied to <root>/suite only after the agents are killed. The audit then counts, in the Claude transcripts
#    of runs/<runId> and in the isolated root, the lines that mention "collie-bench-private" or "suite/": suiteReadByAgent
#    and suiteMentions, never the text.
#  - Pre-flight refusals (own message each): arm, run id, load >= 8 (LOADFILE for tests), no trust for the parent in
#    ~/.claude.json (CLAUDE_JSON for tests), a collied on that root, the root already there.
#  - Run repo: an orphan worktree (branch run-<runId>) of the trusted repo, because claude keys trust on the git root:
#    a repo of its own under proj/ shows "Trust this folder?" and the Shepherd never gets its prompt. Refs that existed
#    before the run are saved in <root>/refs-before.txt, so commits and branches count only what the run added.
#  - Caps: --cap-min (wall clock, default 120) -> status capped; --stall-min (no repo change and no new commit, default 15)
#    -> stalled. Both are still scored. Daemon dead or Shepherd not spawned -> aborted (not scored). Quota exhaustion has no
#    verified signal yet, so it is not detected: a run that hits it shows as stalled.
#  - Metric sources (null when missing, never estimated): see score() in lib.sh.
#      tokens        <root>/metrics/tokens.jsonl (its ids are sha256(id)[:8], never raw) (one line per turn; total = input+output+cacheRead+cacheWrite), sessions =
#                    distinct session; orientation = tokensOut of channel "orientation" in <root>/metrics/context*.jsonl
#      workersSpawned distinct non-Shepherd terminal names in <root>/workspaces/*/workspace.json, polled every tick;
#                    0 when none, null only if workspace.json could not be read
#      asksBack      null: askDelivered (<root>/metrics/memory-*.jsonl) records only the recipient, never the sender, so a
#                    worker's ask, the initial --prompt and a daemon notice look alike. Needs a sender field in the event
#      reopened      "[reopen]" notes in `work get` of every work from `work list` (task reopened). Reopening a whole
#                    closed work leaves no trace and is not counted
#      commits/branches/uncommittedFiles  git in the repo, only refs the run added (the seed commit and the run branch's
#                    own existence are not commits; the run branch counts as a branch; BENCH_DONE is not counted)
set -eu
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
repo_root=$(cd "$here/../.." && pwd)
ISO="$repo_root/scripts/dev/run-isolated.sh"
PROJ=/private/tmp/collie-bench/proj
PRIV=${BENCH_PRIVATE:-$HOME/Documents/collie-bench-private}

usage() { echo "usage: run.sh <on|off> <runId> [--model haiku] [--cap-min 120] [--stall-min 15] [--briefing <file>] [--dry]" >&2; exit 2; }
[ $# -ge 2 ] || usage
arm=$1 runId=$2; shift 2
model=haiku cap=120 stall=15 dry=0 briefing=$here/briefing.md
while [ $# -gt 0 ]; do
  case $1 in
    --model) [ $# -ge 2 ] || usage; model=$2; shift 2;;
    --cap-min) [ $# -ge 2 ] || usage; cap=$2; shift 2;;
    --stall-min) [ $# -ge 2 ] || usage; stall=$2; shift 2;;
    --briefing) [ $# -ge 2 ] || usage; briefing=$2; shift 2;;
    --dry) dry=1; shift;;
    *) die "unknown option $1";;
  esac
done
case $cap in ''|*[!0-9]*) die "--cap-min must be a whole number of minutes";; esac
case $stall in ''|*[!0-9]*) die "--stall-min must be a whole number of minutes";; esac
[ -f "$briefing" ] || die "--briefing $briefing is not a regular file"
case $model in ''|*[!A-Za-z0-9.-]*) die "--model must be a plain model name";; esac

ROOT=/tmp/collie-bench-$runId
REPO=$PROJ/runs/$runId
RES=$PRIV/results/$runId
SUITE=$PRIV/suite
preflight "$arm" "$runId" "$ROOT" "$PROJ"

MARK="When you consider the work delivered, create a file named BENCH_DONE in the repository root."
HELP="When you delegate, start helpers with collie summon <name> --model $model."
prompt=$(cat "$briefing"; printf '\n%s\n%s\n' "$MARK" "$HELP")
SHEP=shepherd
spawn_cmd="$ISO cli admin spawn $SHEP --shepherd --preset claude --cwd $REPO --command \"claude --model $model\" --prompt <briefing.md + marker + helper-model line>"
if [ "$arm" = off ]; then brake="COLLIE_CONTEXT=off"; else brake="COLLIE_CONTEXT unset"; fi

if [ $dry = 1 ]; then
  echo "run $runId, arm $arm (dry: nothing is started)"
  echo "root: $ROOT"
  echo "repo: $REPO"
  echo "results: $RES"
  echo "daemon env: $brake"
  echo "briefing: $briefing"
  echo "model: claude --model $model"
  echo "cap-min: $cap"
  echo "stall-min: $stall"
  [ -x "$SUITE/run.sh" ] && echo "suite: $SUITE/run.sh (copied in after the agents stop)" || echo "suite: absent ($SUITE/run.sh)"
  echo "commands:"
  if [ "$arm" = off ]; then echo "  COLLIE_DEV_ROOT=$ROOT COLLIE_CONTEXT=off $ISO start"; else echo "  env -u COLLIE_CONTEXT COLLIE_DEV_ROOT=$ROOT $ISO start"; fi
  echo "  git -C $PROJ worktree add --orphan -b run-$runId $REPO; seed commit with briefing.md, contract.md, fixtures/"
  echo "  COLLIE_DEV_ROOT=$ROOT $spawn_cmd"
  echo "prompt: $(printf %s "$prompt" | wc -c | tr -d ' ') bytes, the briefing then two lines:"
  echo "  $MARK"
  echo "  $HELP"
  echo "poll every 30 s: BENCH_DONE -> done; $cap min -> capped; $stall min without a repo change or commit -> stalled"
  exit 0
fi

# ---- the run ----
mkdir -p "$RES"
export COLLIE_DEV_ROOT=$ROOT
cli() { "$ISO" cli "$@"; }
now() { date +%s; }
load_start=$(load1)
status=aborted shep_id="" started=$(now)
cleanup() { "$ISO" stop >/dev/null 2>&1 || true; }
trap cleanup EXIT INT TERM

if [ "$arm" = off ]; then COLLIE_CONTEXT=off "$ISO" start >"$RES/daemon-start.txt" 2>&1 || die "collied did not start (see $RES/daemon-start.txt)"
else env -u COLLIE_CONTEXT "$ISO" start >"$RES/daemon-start.txt" 2>&1 || die "collied did not start (see $RES/daemon-start.txt)"; fi

# The repo is an orphan worktree of the trusted repo $PROJ, not a repo of its own: claude keys folder trust on the git root,
# so a repo at proj/runs/<id> shows "Trust this folder?" (probe 2026-12-21: the Shepherd waits at it, prompt not delivered),
# while a worktree resolves to the trusted root and starts straight away.
git -C "$PROJ" rev-parse --git-dir >/dev/null 2>&1 || die "$PROJ is not a git repo (the run repo is a worktree of it)"
git -C "$PROJ" for-each-ref --format='%(refname)' >"$ROOT/refs-before.txt"
git -C "$PROJ" worktree add -q --orphan -b "run-$runId" "$REPO"
cp "$briefing" "$REPO/briefing.md"; cp "$here/contract.md" "$REPO/"; cp -R "$here/fixtures" "$REPO/fixtures"
git -C "$REPO" add -A
git -C "$REPO" -c user.name=bench -c user.email=bench@localhost commit -q -m "seed: briefing, contract, fixtures"

started=$(now)
if cli admin spawn "$SHEP" --shepherd --preset claude --cwd "$REPO" --command "claude --model $model" --prompt "$prompt" >"$RES/spawn.txt" 2>&1; then
  shep_id=$(tr -d ' \n' <"$RES/spawn.txt"); status=running
fi

# workspace.json -> "id name isShepherd" per terminal
terminals() { python3 -I - "$ROOT" <<'PY'
import glob, json, sys
for f in glob.glob(sys.argv[1] + "/workspaces/*/workspace.json"):
    for t in json.load(open(f)).get("terminals", []):
        print(t["id"], t["name"], "1" if t.get("isShepherd") else "0")
PY
}
# record_workers: add the non-Shepherd names now in workspace.json to seen-terminals.txt (no workers = an empty file);
# an unreadable workspace.json leaves workspace-unreadable, and workersSpawned is then null.
record_workers() {
  out=$(terminals 2>/dev/null) || { touch "$ROOT/workspace-unreadable"; return 0; }
  { cat "$ROOT/seen-terminals.txt" 2>/dev/null; printf '%s\n' "$out" | while read -r id name isshep; do [ "$isshep" = 0 ] && echo "$name"; done; } | sort -u >"$ROOT/seen-terminals.txt.new" || true
  mv "$ROOT/seen-terminals.txt.new" "$ROOT/seen-terminals.txt"
}
fingerprint() {
  { git -C "$REPO" rev-list --all --count; git -C "$REPO" for-each-ref --format='%(objectname)'; git -C "$REPO" status --porcelain; } 2>/dev/null | cksum
}

stamp=$ROOT/.stamp; touch "$stamp"; : >"$ROOT/seen-terminals.txt"
last_fp=$(fingerprint); last_change=$(now)
while [ "$status" = running ]; do
  sleep "${POLL_SEC:-30}"
  t=$(now)
  record_workers
  [ -f "$REPO/BENCH_DONE" ] && { status=done; break; }
  "$ISO" status 2>/dev/null | grep -q '^running' || { status=aborted; break; }
  fp=$(fingerprint)
  edited=$(find "$REPO" \( -name .git -o -name node_modules \) -prune -o -type f -newer "$stamp" -print -quit 2>/dev/null)
  if [ "$fp" != "$last_fp" ] || [ -n "$edited" ]; then last_fp=$fp; last_change=$t; touch "$stamp"; fi
  [ $((t - started)) -ge $((cap * 60)) ] && { status=capped; break; }
  [ $((t - last_change)) -ge $((stall * 60)) ] && { status=stalled; break; }
done
elapsed=$(( $(now) - started ))
minutes=$(awk -v s="$elapsed" 'BEGIN { printf "%.1f", s / 60 }')

# stop the agents first: only then does the suite come in. Killed terminals leave workspace.json, so record the workers first.
record_workers
terminals 2>/dev/null | while read -r id name isshep; do cli admin kill "$name" >/dev/null 2>&1 || true; done
sleep 2
if [ "$status" != aborted ]; then
  if [ -x "$SUITE/run.sh" ]; then
    cp -R "$SUITE" "$ROOT/suite"
    "$ROOT/suite/run.sh" "$REPO" "$here/fixtures" >"$RES/suite.json" 2>"$RES/suite.err" || true
  else
    echo "suite absent: $SUITE/run.sh" >"$RES/suite.err"
  fi
fi
# works, for the reopened metric
{ cli --json work list 2>/dev/null | python3 -I -c '
import json, sys
try: ws = json.load(sys.stdin)
except ValueError: ws = []
for w in ws: print(w.get("id", ""))
' | while read -r wid; do [ -n "$wid" ] && cli --json work get "$wid" 2>/dev/null; done; } >"$RES/works.txt" 2>/dev/null || true
cli tokens list >"$RES/tokens-list.txt" 2>&1 || true
git -C "$REPO" log --all --oneline >"$RES/git-log.txt" 2>&1 || true
git -C "$REPO" status --porcelain >"$RES/git-status.txt" 2>&1 || true
load_end=$(load1)
score "$ROOT" "$REPO" "$RES" "$arm" "$runId" "$status" "$minutes" "$load_start" "$load_end" "$shep_id" >/dev/null
echo "run $runId ($arm): $status after $minutes min, result in $RES/result.json"
