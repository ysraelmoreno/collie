#!/bin/sh
# run.sh <on|off> <runId> [--model haiku] [--cap-min 120] [--stall-min 15] [--briefing <file>] [--dry]
#
# One benchmark run: an isolated collied (scripts/dev/run-isolated.sh, root /tmp/collie-bench-<runId>) with the context
# brake set by the arm, a fresh repo with the briefing, a Shepherd given the briefing, a poll loop with two caps, then the
# hidden suite on the working tree and result.json. Never touches the installed Collie, /tmp/collie-dev or
# /tmp/collie-onboarding. No money in any output.
#
# Design A: the Shepherd runs the job as a Collie work (a loop, a fresh agent per attempt) in a paddock, with the same four
# invented memories seeded in both arms, so the arms differ in the context brake only. COLLIE_CONTEXT gates the output budget,
# state, the loop's packet memories and prior report, reports, rotation and dream; the memory hook, rules and orientation
# are not gated.
#
# Decisions the plan left open:
#  - Suite: $BENCH_PRIVATE/suite/run.sh <repoPath> <fixturesDir> (prints {checks:[...],passed,total}). BENCH_PRIVATE defaults
#    to ~/Documents/collie-bench-private. Absent suite: tolerated in --dry; in a real run the suite fields are null.
#    Fixtures given to the suite are the public ones in this directory, not the copy the agents could have edited.
#  - Results: $BENCH_PRIVATE/results/<runId>/ (result.json plus raw outputs). Never into the repo.
#  - Prompt: the briefing file, untouched, plus three final parts, the work block below being the last: create BENCH_DONE in the repo root, and "When you delegate,
#    start helpers with collie summon <name> --model <model>" (the same --model as the Shepherd's, so helpers do not fall
#    back to claude's costlier default; neutral, identical in both arms; not in briefing.md nor the seed commit).
#    --briefing <file> picks another one (a regular file; default briefing.md here, e.g. a one-line brief for a smoke run).
#    The seed commit holds the chosen file as briefing.md, so workers can read it; contract.md and fixtures/ are seeded too.
#    --dry prints the prompt length in bytes (what is sent, without the trailing newline) and the two appended lines.
#  - Work block (same text in both arms): run the job as a work: `collie work start`, at least 3 tasks each with a --check, then
#    `collie work run --max 9 --tries 3 --parallel 1 --model <model>` (flags from `collie work run --help`; --max counts all
#    attempts, 9 = 3 tasks x 3 tries), and wait for the loop before BENCH_DONE. Not in briefing.md nor the seed commit.
#  - Curator: `memory save` queues curator jobs and the daemon then runs a provider (claude haiku). The CLI refuses cap 0, but
#    curator/config.json {"cap":0} read at daemon start turns it off (status reason "off", no curatorRun event, no usage file;
#    probe 2026-12-21). run.sh writes it before the daemon starts, in both arms.
#  - Seed: seed.sh, right after the daemon starts: four invented memories (a pitfall, two decisions, a map entry), global scope,
#    pinned, each with a --quando. Global, so no .collie/ shows up in the run repo. The ids go to results/<runId>/seed.txt.
#  - Paddock: `work run` needs a Shepherd in a paddock and, without the app, a paddock trusted for loops (else it waits 600 s for
#    an owner's card). run.sh creates paddock "b-<runId>" off the run repo (a daemon-made worktree, proj/.collie/paddocks/b-<runId>,
#    so still a worktree of the trusted project), trusts it with `admin paddock trust-loops --paddock <id> --on` (the id, not
#    the name) and spawns the Shepherd with --paddock b-<runId> (a fixed name collided in the shared proj repo on the second run: branch collie/bench and its dir). The paddock is where the work lands: the suite, the git metrics and
#    BENCH_DONE use its path ($WORKDIR); the run repo only holds the seed commit. branches counts the run branch and collie/b-<runId>.
#  - Rules: three neutral lines via --rules on the Shepherd's admin spawn, same in both arms (the rules channel is not gated).
#  - Stall: a loop's attempt works in a temporary worktree outside the repo, so the repo can sit still for a whole turn. The
#    fingerprint therefore also holds the work list (open tasks, loop line) and the size of metrics/tokens.jsonl (a line per
#    finished turn). One turn longer than --stall-min with none of those moving still reads as stalled. The 120 min cap is
#    unchanged: it is what ends a long loop (the loop's own --budget is 4 h).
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
#      memory        bytes: sum of bytesOut of channel "memory" in <root>/metrics/context*.jsonl; injectedEvents: lines of type
#                    "injected" in <root>/metrics/memory-*.jsonl. Sanity checks that the seed arrived: they should match across arms
#      workTasksTotal/workTasksDone/attemptsPerTask   tasks (state "done"; "tries" per task, null when absent) of every work in
#                    results/<runId>/works.txt (`work get` of each work in `work list`); null when that file is missing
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

usage() { echo "usage: run.sh <on|off> <runId> [--model haiku] [--cap-min 120] [--stall-min 15] [--briefing <file>] [--kill-first-attempt] [--dry]" >&2; exit 2; }
[ $# -ge 2 ] || usage
arm=$1 runId=$2; shift 2
model=haiku cap=120 stall=15 dry=0 killfirst=0 briefing=$here/briefing.md
while [ $# -gt 0 ]; do
  case $1 in
    --model) [ $# -ge 2 ] || usage; model=$2; shift 2;;
    --cap-min) [ $# -ge 2 ] || usage; cap=$2; shift 2;;
    --stall-min) [ $# -ge 2 ] || usage; stall=$2; shift 2;;
    --briefing) [ $# -ge 2 ] || usage; briefing=$2; shift 2;;
    --kill-first-attempt) killfirst=1; shift;;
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
WORKBLK="Run this job as a Collie work, not by hand. Start it with collie work start \"<title>\". Add at least 3 tasks with collie work task add \"<title>\" --check \"<command>\", where each check is a shell command you can run that exits 0 when that part is done (for example the data layer, the API, the pages). Then run collie work run --max 9 --tries 3 --parallel 1 --model $model and wait for the loop to end before you create BENCH_DONE."
RULES="Keep each change small and commit it with a clear message.
Run a task's check before you call it done.
Do not edit files outside the repository."
prompt=$(cat "$briefing"; printf '\n%s\n%s\n%s\n' "$MARK" "$HELP" "$WORKBLK")
SHEP=shepherd
# per run: the paddock's branch (collie/<name>) and dir (proj/.collie/paddocks/<name>) live in the shared proj repo
PADDOCK=b-$runId
spawn_cmd="$ISO cli admin spawn $SHEP --shepherd --preset claude --paddock $PADDOCK --command \"claude --model $model\" --rules <3 neutral lines> --prompt <briefing.md + marker + helper-model line + work block>"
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
  echo "  write $ROOT/curator/config.json {\"cap\":0} before the daemon starts (no curator provider runs on a save)"
  echo "  $here/seed.sh $ISO $RES/seed.txt   (right after the daemon starts)"
  echo "  git -C $PROJ worktree add --orphan -b run-$runId $REPO; seed commit with briefing.md, contract.md, fixtures/"
  echo "  COLLIE_DEV_ROOT=$ROOT $ISO cli paddock create $PADDOCK --repo $REPO"
  echo "  COLLIE_DEV_ROOT=$ROOT $ISO cli admin paddock trust-loops --paddock <paddock id> --on"
  echo "  COLLIE_DEV_ROOT=$ROOT $spawn_cmd"
  echo "prompt: $(printf %s "$prompt" | wc -c | tr -d ' ') bytes, the briefing then these lines:"
  echo "  $MARK"
  echo "  $HELP"
  echo "  $WORKBLK"
  echo "rules: $(printf %s "$RULES" | wc -l | tr -d ' ') lines + 1, via --rules on the admin spawn"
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

# the curator off, before the daemon reads its config: seeding saves memories and a save would queue curator jobs that run claude
mkdir -p "$ROOT/curator" && chmod 700 "$ROOT" && echo '{"cap":0}' >"$ROOT/curator/config.json"
if [ "$arm" = off ]; then COLLIE_CONTEXT=off "$ISO" start >"$RES/daemon-start.txt" 2>&1 || die "collied did not start (see $RES/daemon-start.txt)"
else env -u COLLIE_CONTEXT "$ISO" start >"$RES/daemon-start.txt" 2>&1 || die "collied did not start (see $RES/daemon-start.txt)"; fi

"$here/seed.sh" "$ISO" "$RES/seed.txt" >"$RES/seed.log" 2>&1 || die "seed.sh failed (see $RES/seed.log)"

# The repo is an orphan worktree of the trusted repo $PROJ, not a repo of its own: claude keys folder trust on the git root,
# so a repo at proj/runs/<id> shows "Trust this folder?" (probe 2026-12-21: the Shepherd waits at it, prompt not delivered),
# while a worktree resolves to the trusted root and starts straight away.
git -C "$PROJ" rev-parse --git-dir >/dev/null 2>&1 || die "$PROJ is not a git repo (the run repo is a worktree of it)"
git -C "$PROJ" for-each-ref --format='%(refname)' >"$ROOT/refs-before.txt"
git -C "$PROJ" worktree add -q --orphan -b "run-$runId" "$REPO"
cp "$briefing" "$REPO/briefing.md"; cp "$here/contract.md" "$REPO/"; cp -R "$here/fixtures" "$REPO/fixtures"
git -C "$REPO" add -A
git -C "$REPO" -c user.name=bench -c user.email=bench@localhost commit -q -m "seed: briefing, contract, fixtures"

# the paddock the loop needs: a worktree off the run repo, trusted for loops (admin paddock trust-loops takes the id)
(cd "$REPO" && cli --json paddock create "$PADDOCK" --repo "$REPO") >"$RES/paddock.json" 2>&1 || die "paddock create failed (see $RES/paddock.json)"
WORKDIR=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["path"])' "$RES/paddock.json") || die "no path in $RES/paddock.json"
pid=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["id"])' "$RES/paddock.json") || die "no id in $RES/paddock.json"
cli admin paddock trust-loops --paddock "$pid" --on >"$RES/trust.txt" 2>&1 || die "trust-loops failed (see $RES/trust.txt)"

started=$(now)
if cli admin spawn "$SHEP" --shepherd --preset claude --paddock "$PADDOCK" --command "claude --model $model" --rules "$RULES" --prompt "$prompt" >"$RES/spawn.txt" 2>&1; then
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
  { git -C "$WORKDIR" rev-list --all --count; git -C "$WORKDIR" for-each-ref --format='%(objectname)'; git -C "$WORKDIR" status --porcelain
    cli --json work list; wc -c <"$ROOT/metrics/tokens.jsonl"; } 2>/dev/null | cksum
}

# --kill-first-attempt (same trigger in both arms): the first loop worker terminal seen (its name ends in -t<N>, so a helper the Shepherd summons is not hit) is killed with `admin kill` KILL_AFTER_SEC
# (default 10) seconds after it first appears, before its attempt can commit and turn its check green (a first try killed after
# the commit still passes: seen in k2-on). The instant and name go to $RES/forced-kill.txt. The retry then starts from what the dead
# attempt left: the packet's prior record and report are the variable under test (the brake gates them).
killed=0 seen_at=0 victim=
stamp=$ROOT/.stamp; touch "$stamp"; : >"$ROOT/seen-terminals.txt"
last_fp=$(fingerprint); last_change=$(now)
while [ "$status" = running ]; do
  sleep "${POLL_SEC:-30}"
  t=$(now)
  record_workers
  if [ "$killfirst" = 1 ] && [ "$killed" = 0 ]; then
    if [ -z "$victim" ]; then
      victim=$(terminals 2>/dev/null | while read -r id name isshep; do if [ "$isshep" = 0 ] && printf '%s' "$name" | grep -q -e '-t[0-9][0-9]*$'; then echo "$name"; break; fi; done)
      [ -n "$victim" ] && seen_at=$t
    elif [ $((t - seen_at)) -ge "${KILL_AFTER_SEC:-10}" ]; then
      cli admin kill "$victim" >"$RES/forced-kill.out" 2>&1 || true
      echo "killed $victim at $(( t - started )) s, $(( t - seen_at )) s after it appeared" >"$RES/forced-kill.txt"; killed=1
    fi
  fi
  [ -f "$WORKDIR/BENCH_DONE" ] && { status=done; break; }
  "$ISO" status 2>/dev/null | grep -q '^running' || { status=aborted; break; }
  fp=$(fingerprint)
  edited=$(find "$WORKDIR" \( -name .git -o -name node_modules \) -prune -o -type f -newer "$stamp" -print -quit 2>/dev/null)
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
    "$ROOT/suite/run.sh" "$WORKDIR" "$here/fixtures" >"$RES/suite.json" 2>"$RES/suite.err" || true
  else
    echo "suite absent: $SUITE/run.sh" >"$RES/suite.err"
  fi
fi
cli tokens list >"$RES/tokens-list.txt" 2>&1 || true
git -C "$WORKDIR" log --all --oneline >"$RES/git-log.txt" 2>&1 || true
git -C "$WORKDIR" status --porcelain >"$RES/git-status.txt" 2>&1 || true
load_end=$(load1)
score "$ROOT" "$WORKDIR" "$RES" "$arm" "$runId" "$status" "$minutes" "$load_start" "$load_end" "$shep_id" >/dev/null
echo "run $runId ($arm): $status after $minutes min, result in $RES/result.json"
