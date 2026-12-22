#!/bin/sh
# run.sh <on|off> <runId> [--target nestjs (arms A|B|C|S)] [--model haiku] [--cap-min 120] [--stall-min 15] [--briefing <file>] [--dry]
#   nestjs-v2 only, for a smoke: [--change-request <file>] replaces the phase 2 message, [--no-suite] skips the hidden suite
#   (result.json then says suitesSkipped).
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
#  - Arm S (--target nestjs): A's setup (paddock, seed, rules, brake on) but no work loop: the Shepherd summons at most 6
#    helpers and sends them typed asks. Tokens are the transcripts' of every session of the run, arm C's method (the ledger total
#    beside them); delegation counts come from nestjs/arm_s.py. The stall fingerprint also holds the size of the transcripts of
#    every terminal of the run, so a Shepherd waiting on a helper mid-turn is not stalled. Leftover helpers are killed with the
#    rest (the daemon is this run's own), and their worktrees removed before scoring.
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

usage() { echo "usage: run.sh <on|off> <runId> [--target nestjs (arms A|B|C|S)] [--model haiku] [--cap-min 120] [--stall-min 15] [--briefing <file>] [--change-request <file>] [--no-suite] [--kill-first-attempt] [--dry]" >&2; exit 2; }
[ $# -ge 2 ] || usage
arm=$1 runId=$2; shift 2
model="" cap=120 stall=15 dry=0 killfirst=0 briefing="" target=panel change="" nosuite=0
while [ $# -gt 0 ]; do
  case $1 in
    --model) [ $# -ge 2 ] || usage; model=$2; shift 2;;
    --cap-min) [ $# -ge 2 ] || usage; cap=$2; shift 2;;
    --stall-min) [ $# -ge 2 ] || usage; stall=$2; shift 2;;
    --briefing) [ $# -ge 2 ] || usage; briefing=$2; shift 2;;
    --change-request) [ $# -ge 2 ] || usage; change=$2; shift 2;;
    --no-suite) nosuite=1; shift;;
    --kill-first-attempt) killfirst=1; shift;;
    --dry) dry=1; shift;;
    --target) [ $# -ge 2 ] || usage; target=$2; shift 2;;
    *) die "unknown option $1";;
  esac
done
# --target nestjs (benchmarks/nestjs): arms A (Collie, work block with --parallel 3), B (A with the brake off), C (a plain claude).
# Everything below that is not gated on $nest is the panel's code, unchanged. arm is on|off for it: A=on, B=off, C=on (no brake
# in C, there is no daemon context to gate); label is what result.json says.
label=$arm plain=0 nest=0 team=0 v2=0
nestdir=$(cd "$here/../nestjs" && pwd)
case $target in
  panel) [ -n "$model" ] || model=haiku; [ -n "$briefing" ] || briefing=$here/briefing.md;;
  nestjs) nest=1
    case $arm in A) arm=on;; B) arm=off;; C) arm=on plain=1;; S) arm=on team=1;; *) die "arm must be A, B or C (or S) for --target nestjs, got '$arm'";; esac
    [ -n "$model" ] || model=sonnet; [ -n "$briefing" ] || briefing=$nestdir/briefing.md;;
  # two phases in one repo (nestjs/v2): contract v1.1, then the change request typed into the same session. Arms C and S.
  nestjs-v2) nest=1 v2=1
    case $arm in C) arm=on plain=1;; S) arm=on team=1;; *) die "--target nestjs-v2 has arms C and S only (A and B are not part of v2), got '$arm'";; esac
    [ -n "$model" ] || model=sonnet; [ -n "$briefing" ] || briefing=$nestdir/v2/briefing-p1.md;;
  *) die "--target must be panel or nestjs (or nestjs-v2), got '$target'";;
esac
[ $v2 = 1 ] || { [ -z "$change" ] && [ $nosuite = 0 ]; } || die "--change-request and --no-suite are for --target nestjs-v2 only"
CHANGE=${change:-$nestdir/v2/change-request.md}
[ $v2 = 0 ] || [ -f "$CHANGE" ] || die "--change-request $CHANGE is not a regular file"
[ $killfirst = 0 ] || [ $plain$team = 00 ] || die "--kill-first-attempt needs a loop: not in arm C or S"
case $cap in ''|*[!0-9]*) die "--cap-min must be a whole number of minutes";; esac
case $stall in ''|*[!0-9]*) die "--stall-min must be a whole number of minutes";; esac
[ -f "$briefing" ] || die "--briefing $briefing is not a regular file"
case $model in ''|*[!A-Za-z0-9.-]*) die "--model must be a plain model name";; esac

ROOT=/tmp/collie-bench-$runId
REPO=$PROJ/runs/$runId
RES=$PRIV/results/$runId
SUITE=$PRIV/suite
NEST_MODULES=${NEST_MODULES:-$PRIV/nestjs/node_modules}
[ $nest = 1 ] && SUITE=$PRIV/nestjs/suite
[ $v2 = 0 ] || SUITE=$PRIV/nestjs/v2/suite
preflight "$arm" "$runId" "$ROOT" "$PROJ"
if [ $nest = 1 ]; then
  . "$nestdir/nest-lib.sh"
  [ $v2 = 0 ] || . "$nestdir/v2/two-phase.sh"
  if [ $dry = 0 ]; then
    [ -d "$NEST_MODULES" ] || die "no prebuilt node_modules at $NEST_MODULES (set NEST_MODULES); the install cannot be a variable of the run"
    [ -d "$nestdir/seed" ] || die "no seed at $nestdir/seed"
    if [ $v2 = 1 ]; then
      for f in contract-v1.1.md contract-v2.md; do [ -f "$nestdir/v2/$f" ] || die "missing $nestdir/v2/$f"; done
      [ $nosuite = 1 ] || [ -x "$SUITE/run.sh" ] || die "no v2 suite at $SUITE/run.sh: phase 1 is measured with it before phase 2"
    fi
    # claude alone runs without Collie's hooks, which also decide permission questions for A and B; the permission flags of
    # the plain claude are the owner's call, so they are never defaulted: NEST_C_CLAUDE_ARGS="--permission-mode ..." (or "-" for none)
    [ $plain = 0 ] || [ -n "${NEST_C_CLAUDE_ARGS:-}" ] || die "arm C needs NEST_C_CLAUDE_ARGS (the permission flags of the plain claude, use exactly \"--permission-mode acceptEdits --allowedTools Bash Edit Write Read Glob Grep\", the autonomy arms A and B have without the dangerous-mode dialog; \"-\" for none): it was never run unattended without Collie's hooks"
    [ $plain = 0 ] || [ -z "$(user_collie_config)" ] || die "arm C is not clean: $(user_collie_config | tr '\n' ';') (see preflight-nest.sh)"
  fi
fi

MARK="When you consider the work delivered, create a file named BENCH_DONE in the repository root."
HELP="When you delegate, start helpers with collie summon <name> --model $model."
WORKBLK="Run this job as a Collie work, not by hand. Start it with collie work start \"<title>\". Add at least 3 tasks with collie work task add \"<title>\" --check \"<command>\", where each check is a shell command you can run that exits 0 when that part is done (for example the data layer, the API, the pages). Then run collie work run --max 9 --tries 3 --parallel 1 --model $model and wait for the loop to end before you create BENCH_DONE."
RULES="Keep each change small and commit it with a clear message.
Run a task's check before you call it done.
Do not edit files outside the repository."
prompt=$(cat "$briefing"; printf '\n%s\n%s\n%s\n' "$MARK" "$HELP" "$WORKBLK")
SHEP=shepherd
if [ $nest = 1 ]; then
  # A and B: the work block with three at a time, and the line that tells the Shepherd to split the independent modules.
  # C: the briefing and the neutral marker only, no Collie word anywhere.
  WORKBLK=$(printf %s "$WORKBLK" | sed 's/--parallel 1/--parallel 3/; s/--max 9/--max 18/')
  SPLIT="Split the independent modules among helpers, one task per module, so up to three are built at the same time. Give every task its own --scope with the folder globs it touches (for example src/projects/** and test/projects*), because with --parallel only tasks whose scopes do not overlap run at the same time, and never re-add a task without its scope."
  if [ $plain = 1 ]; then prompt=$(cat "$briefing"; printf '\n%s\n' "$MARK")
  else prompt=$(cat "$briefing"; printf '\n%s\n%s\n%s\n%s\n' "$MARK" "$HELP" "$WORKBLK" "$SPLIT"); fi
  [ $plain = 0 ] || SHEP=solo
  CARGS=${NEST_C_CLAUDE_ARGS:-}; [ "$CARGS" != - ] || CARGS=""
  # S: the Shepherd delegates by hand to summoned terminals instead of running a work loop. A public benchmark artifact.
  SHEPBLK="You are the Shepherd of this job: you coordinate, and you do not write module code. The only code you write is the shared interfaces below and the glue needed to integrate the helpers' work. Keep your own context small: read a helper's code only when an integration problem makes you.
The goal is to finish as fast as possible by running as many helpers at the same time as makes sense, at most 6 alive at once. Starting 1 or 2 helpers and waiting for them is the wrong shape for this job.
Do not make helpers wait for each other. First, you fix the shared interfaces in one short commit on your branch: the error shape and filter, the signatures of the auth guard and the roles decorator, the pagination helper, the record and id helpers, the module registration pattern, and the types the modules import from each other. Read contract.md for that, take only a few minutes, and write signatures and stubs, not module logic. Then, in the same turn, summon all the helpers and send all their asks, one per module or per coherent group of modules, each branching from that commit.
Modules are the unit of work. All the real work goes to helpers, the foundation implementations (such as auth and users) included, in parallel with the other modules, with file scopes that never overlap. A module that needs another module's code uses the shared interface and a stub or the behaviour contract.md describes, and integration reconciles them.
Start each helper with collie summon <name> --model $model (no --paddock). At most 6 helpers alive at once, and never more than 6 in total unless you dismiss one first (collie dismiss <name>).
Give each helper one ask: collie ask <name> --no-wait --objective \"<what to deliver>\" --constraints \"<its limits>\" --ref \"contract.md <section>\". In the constraints give it its own file scope (folder globs that no other helper has), and tell it to work in its own worktree (git worktree add .worktrees/<name> -b helper/<name> <the interfaces commit>, then ln -s ../../node_modules .worktrees/<name>/node_modules), to run its module's tests there, to commit early and often, and to report the branch and the commit as soon as its own module's tests pass.
While the helpers work you may wait with collie wait or poll. Start merging as soon as the first reports arrive; do not wait for all of them.
Integrate by merging the helper branches in dependency order and resolving any conflicts. Then remove the helper worktrees (git worktree remove .worktrees/<name>) but keep their branches, run npm test and npm run check, check the result against contract.md, dismiss the helpers, and only then create BENCH_DONE as said above."
  [ $team = 0 ] || prompt=$(cat "$briefing"; printf '\n%s\n%s\n%s\n' "$MARK" "$HELP" "$SHEPBLK")
fi
# per run: the paddock's branch (collie/<name>) and dir (proj/.collie/paddocks/<name>) live in the shared proj repo
PADDOCK=b-$runId
spawn_cmd="$ISO cli admin spawn $SHEP --shepherd --preset claude --paddock $PADDOCK --command \"claude --model $model\" --rules <3 neutral lines> --prompt <briefing.md + marker + helper-model line + work block>"
[ $team = 0 ] || spawn_cmd="$ISO cli admin spawn $SHEP --shepherd --preset claude --paddock $PADDOCK --command \"claude --model $model\" --rules <3 neutral lines> --prompt <briefing.md + marker + helper-model line + shepherd block>"
if [ "$arm" = off ]; then brake="COLLIE_CONTEXT=off"; else brake="COLLIE_CONTEXT unset"; fi
if [ $plain = 1 ]; then spawn_cmd="$ISO cli admin spawn $SHEP --preset custom --command \"sh $nestdir/arm-c-claude.sh $model $RES/arm-c-prompt.md $RES/arm-c $CARGS\" (from the run repo; a plain terminal: not a shepherd, no paddock, no rules, no prompt from the daemon)"; fi

if [ $dry = 1 ] && [ $nest = 1 ]; then
  echo "run $runId, target $target, arm $label (dry: nothing is started)"
  echo "root: $ROOT"
  echo "repo: $REPO"
  echo "results: $RES"
  if [ $plain = 1 ]; then echo "daemon env: COLLIE_CONTEXT unset (arm C: no loop, memory or seed)"; else echo "daemon env: $brake"; fi
  echo "briefing: $briefing"
  echo "model: claude --model $model"
  echo "cap-min: $cap"
  echo "stall-min: $stall"
  if [ $v2 = 1 ]; then echo "seed: $nestdir/seed + briefing.md + contract.md (contract-v1.1.md)"
  else echo "seed: $nestdir/seed + briefing.md + contract.md"; fi
  [ -d "$NEST_MODULES" ] && echo "node_modules: $NEST_MODULES (present, copied identically into every run's repo)" || echo "node_modules: absent ($NEST_MODULES): a real run refuses to start"
  if [ $nosuite = 1 ]; then echo "suite: skipped (--no-suite)"
  else [ -x "$SUITE/run.sh" ] && echo "suite: $SUITE/run.sh (copied in after the agents stop)" || echo "suite: absent ($SUITE/run.sh)"; fi
  echo "commands:"
  if [ "$arm" = off ]; then echo "  COLLIE_DEV_ROOT=$ROOT COLLIE_CONTEXT=off $ISO start"; else echo "  env -u COLLIE_CONTEXT COLLIE_DEV_ROOT=$ROOT $ISO start"; fi
  echo "  write $ROOT/curator/config.json {\"cap\":0} before the daemon starts"
  if [ $plain = 1 ]; then
    echo "  no seed.sh: arm C gets no memory"
    echo "  git -C $PROJ worktree add --orphan -b run-$runId $REPO; seed commit; node_modules copied into $REPO"
    echo "  write $RES/arm-c-prompt.md (the prompt below); the spawn runs from $REPO"
  else
    echo "  $here/seed.sh $ISO $RES/seed.txt   (right after the daemon starts)"
    echo "  git -C $PROJ worktree add --orphan -b run-$runId $REPO; seed commit; node_modules copied into the paddock"
    echo "  COLLIE_DEV_ROOT=$ROOT $ISO cli paddock create $PADDOCK --repo $REPO"
    echo "  git -C <paddock> reset --hard run-$runId"
    echo "  COLLIE_DEV_ROOT=$ROOT $ISO cli admin paddock trust-loops --paddock <paddock id> --on"
  fi
  echo "  COLLIE_DEV_ROOT=$ROOT $spawn_cmd"
  echo "prompt: $(printf %s "$prompt" | wc -c | tr -d ' ') bytes, the briefing then these lines:"
  echo "  $MARK"
  if [ $team = 1 ]; then
    echo "  $HELP"; printf '%s\n' "$SHEPBLK" | sed 's/^/  /'
    echo "measure: tokens from the transcripts of every terminal of the run (ledger total beside them); helpers sampled every poll, cap 6 flagged in result.json"
    echo "stall: the fingerprint also holds the size of the transcripts of every terminal of the run"
  elif [ $plain = 0 ]; then echo "  $HELP"; echo "  $WORKBLK"; echo "  $SPLIT"; fi
  [ $plain = 1 ] || echo "rules: $(printf %s "$RULES" | wc -l | tr -d ' ') lines + 1, via --rules on the admin spawn"
  if [ $v2 = 1 ]; then
    echo "poll every 30 s, per phase: the marker file -> done; $cap min -> capped; $stall min without a change -> stalled"
    echo "phase 1 ends at BENCH_DONE, then: wait until no transcript grows; suite ($SUITE/run.sh <copy of the tree> 1), statics, tokens and compactions into result.json \"phase1\""
    echo "  contract.md replaced by contract-v2.md and committed by the harness: \"contract v2\""
    echo "  COLLIE_DEV_ROOT=$ROOT $ISO cli --json work chat send \"@$SHEP <$CHANGE, $(printf %s "$(cat "$CHANGE")" | wc -c | tr -d ' ') bytes>\""
    echo "phase 2: timed from that send to BENCH_DONE2, caps restarted; suite phase 2, statics, \"phase2\" and \"total\""
  fi
  exit 0
fi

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
  echo "  git -C <paddock> reset --hard run-$runId"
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

# arm C: lines of the agent's transcript that name Collie (the repo path "collie-bench" does not count): what the plain claude
# was told or shown. 0 with the wrapper's evidence in $RES/arm-c is what "no Collie in reach" looks like after the fact.
arm_c_audit() {
  python3 -I - "$1" "$2" "$nestdir" "$3" <<'PY'
import json, re, sys
run_id, res, nestdir, repo = sys.argv[1:5]
sys.path.insert(0, nestdir)
import transcript_usage   # the same lookup as the tokens (nestjs/transcript_usage.py)
files = transcript_usage.transcripts(repo)
hits = []
for f in files:
    for line in open(f, encoding="utf-8", errors="replace"):
        if re.search("collie", line.replace("collie-bench", ""), re.I):
            hits.append(line.strip()[:200])
json.dump({"transcriptFiles": len(files), "collieMentions": len(hits), "samples": hits[:10]},
          open(f"{res}/arm-c-audit.json", "w"), indent=2)
PY
}

# ---- the run ----
mkdir -p "$RES"
export COLLIE_DEV_ROOT=$ROOT
cli() { "$ISO" cli "$@"; }
now() { date +%s; }
load_start=$(load1)
status=aborted shep_id="" started=$(now)
# workspace.json -> "id name isShepherd" per terminal
terminals() { python3 -I - "$ROOT" <<'PY'
import glob, json, sys
for f in glob.glob(sys.argv[1] + "/workspaces/*/workspace.json"):
    for t in json.load(open(f)).get("terminals", []):
        print(t["id"], t["name"], "1" if t.get("isShepherd") else "0")
PY
}
# the daemon is this run's own (its root), so these are the run's terminals only
kill_terminals() { terminals 2>/dev/null | while read -r id name isshep; do cli admin kill "$name" </dev/null >/dev/null 2>&1 || true; done; }
# arm S: an interrupted run dismisses its helpers before the daemon stops
cleanup() { [ "$team" = 0 ] || kill_terminals; "$ISO" stop >/dev/null 2>&1 || true; }
trap cleanup EXIT INT TERM

# the curator off, before the daemon reads its config: seeding saves memories and a save would queue curator jobs that run claude
mkdir -p "$ROOT/curator" && chmod 700 "$ROOT" && echo '{"cap":0}' >"$ROOT/curator/config.json"
if [ "$arm" = off ]; then COLLIE_CONTEXT=off "$ISO" start >"$RES/daemon-start.txt" 2>&1 || die "collied did not start (see $RES/daemon-start.txt)"
else env -u COLLIE_CONTEXT "$ISO" start >"$RES/daemon-start.txt" 2>&1 || die "collied did not start (see $RES/daemon-start.txt)"; fi

[ $plain = 1 ] || "$here/seed.sh" "$ISO" "$RES/seed.txt" >"$RES/seed.log" 2>&1 || die "seed.sh failed (see $RES/seed.log)"

# The repo is an orphan worktree of the trusted repo $PROJ, not a repo of its own: claude keys folder trust on the git root,
# so a repo at proj/runs/<id> shows "Trust this folder?" (probe 2026-12-21: the Shepherd waits at it, prompt not delivered),
# while a worktree resolves to the trusted root and starts straight away.
git -C "$PROJ" rev-parse --git-dir >/dev/null 2>&1 || die "$PROJ is not a git repo (the run repo is a worktree of it)"
git -C "$PROJ" for-each-ref --format='%(refname)' >"$ROOT/refs-before.txt"
git -C "$PROJ" worktree add -q --orphan -b "run-$runId" "$REPO"
if [ $nest = 1 ]; then
  cp -R "$nestdir/seed/." "$REPO/"; cp "$briefing" "$REPO/briefing.md"
  if [ $v2 = 1 ]; then cp "$nestdir/v2/contract-v1.1.md" "$REPO/contract.md"; else cp "$nestdir/contract.md" "$REPO/"; fi
  git -C "$REPO" add -A
  git -C "$REPO" -c user.name=bench -c user.email=bench@localhost commit -q -m "seed: starting point, briefing, contract"
else
cp "$briefing" "$REPO/briefing.md"; cp "$here/contract.md" "$REPO/"; cp -R "$here/fixtures" "$REPO/fixtures"
git -C "$REPO" add -A
git -C "$REPO" -c user.name=bench -c user.email=bench@localhost commit -q -m "seed: briefing, contract, fixtures"
fi

# nestjs: the prebuilt node_modules goes in uncommitted (ignored by the seed's .gitignore), into the tree the agents work in,
# and its fingerprint must equal the source's: the same install in every run and arm
install_modules() {
  cp -RP "$NEST_MODULES" "$1/node_modules" || die "could not copy node_modules into $1"
  [ "$(modules_fp "$1/node_modules")" = "$(modules_fp "$NEST_MODULES")" ] || die "node_modules in $1 differs from $NEST_MODULES"
  modules_fp "$1/node_modules" >"$RES/modules-fp.txt"
}

# the paddock the loop needs: a worktree off the run repo, trusted for loops (admin paddock trust-loops takes the id)
# arm C has none: claude works in the run repo itself
if [ $plain = 1 ]; then WORKDIR=$REPO
else
(cd "$REPO" && cli --json paddock create "$PADDOCK" --repo "$REPO") >"$RES/paddock.json" 2>&1 || die "paddock create failed (see $RES/paddock.json)"
WORKDIR=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["path"])' "$RES/paddock.json") || die "no path in $RES/paddock.json"
pid=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["id"])' "$RES/paddock.json") || die "no id in $RES/paddock.json"
# the daemon bases a paddock on the branch of the repo's root ($PROJ's), not on the run repo's: move the fresh one to the seed
git -C "$WORKDIR" reset -q --hard "run-$runId" || die "could not move the paddock to the seed (run-$runId)"
cli admin paddock trust-loops --paddock "$pid" --on >"$RES/trust.txt" 2>&1 || die "trust-loops failed (see $RES/trust.txt)"
fi
[ $nest = 0 ] || install_modules "$WORKDIR"
# S: helper worktrees and their node_modules links stay out of status and of a "git add -A" (.gitignore's "node_modules/" does
# not match a link). The file is the trusted repo's, shared by every run; both lines are harmless to the others.
if [ $team = 1 ]; then
  x=$(git -C "$WORKDIR" rev-parse --path-format=absolute --git-common-dir)/info/exclude
  mkdir -p "${x%/*}"
  for l in /.worktrees/ node_modules; do grep -qx "$l" "$x" 2>/dev/null || echo "$l" >>"$x"; done
fi

started=$(now)
if [ $plain = 1 ]; then
  # no daemon-side claude wiring: a custom command whose program is sh (see arm-c-claude.sh); the spawn takes the cwd of the CLI
  printf '%s\n' "$prompt" >"$RES/arm-c-prompt.md"
  if (cd "$REPO" && cli admin spawn "$SHEP" --preset custom --command "sh $nestdir/arm-c-claude.sh $model $RES/arm-c-prompt.md $RES/arm-c $CARGS") >"$RES/spawn.txt" 2>&1; then
    shep_id=$(tr -d ' \n' <"$RES/spawn.txt"); status=running
  fi
elif cli admin spawn "$SHEP" --shepherd --preset claude --paddock "$PADDOCK" --command "claude --model $model" --rules "$RULES" --prompt "$prompt" >"$RES/spawn.txt" 2>&1; then
  shep_id=$(tr -d ' \n' <"$RES/spawn.txt"); status=running
fi

# record_workers: add the non-Shepherd names now in workspace.json to seen-terminals.txt (no workers = an empty file);
# an unreadable workspace.json leaves workspace-unreadable, and workersSpawned is then null.
record_workers() {
  out=$(terminals 2>/dev/null) || { touch "$ROOT/workspace-unreadable"; return 0; }
  { cat "$ROOT/seen-terminals.txt" 2>/dev/null; printf '%s\n' "$out" | while read -r id name isshep; do [ "$isshep" = 0 ] && [ "$name" != "$SHEP" ] && echo "$name"; done; } | sort -u >"$ROOT/seen-terminals.txt.new" || true
  mv "$ROOT/seen-terminals.txt.new" "$ROOT/seen-terminals.txt"
}
fingerprint() {
  { git -C "$WORKDIR" rev-list --all --count; git -C "$WORKDIR" for-each-ref --format='%(objectname)'; git -C "$WORKDIR" status --porcelain
    cli --json work list; wc -c <"$ROOT/metrics/tokens.jsonl"
    [ "$team" = 0 ] || python3 -I "$nestdir/arm_s.py" size "$REPO" "$WORKDIR"; } 2>/dev/null | cksum
}

# --kill-first-attempt (same trigger in both arms): the first loop worker terminal seen (its name ends in -t<N>, so a helper the Shepherd summons is not hit) is killed with `admin kill` KILL_AFTER_SEC
# (default 10) seconds after it first appears, before its attempt can commit and turn its check green (a first try killed after
# the commit still passes: seen in k2-on). The instant and name go to $RES/forced-kill.txt. The retry then starts from what the dead
# attempt left: the packet's prior record and report are the variable under test (the brake gates them).
killed=0 seen_at=0 victim= marker=BENCH_DONE undelivered=
stamp=$ROOT/.stamp; : >"$ROOT/seen-terminals.txt"
# poll_phase: until $marker, a cap, a stall or a dead daemon; sets status, elapsed and minutes. Clocks count from $started.
poll_phase() {
touch "$stamp"
last_fp=$(fingerprint); last_change=$(now)
while [ "$status" = running ]; do
  sleep "${POLL_SEC:-30}"
  t=$(now)
  record_workers
  [ $team = 0 ] || terminals 2>/dev/null | helper_sample "$t" "$shep_id" >>"$ROOT/helper-samples.txt"
  if [ "$killfirst" = 1 ] && [ "$killed" = 0 ]; then
    if [ -z "$victim" ]; then
      victim=$(terminals 2>/dev/null | while read -r id name isshep; do if [ "$isshep" = 0 ] && printf '%s' "$name" | grep -q -e '-t[0-9][0-9]*$'; then echo "$name"; break; fi; done)
      [ -n "$victim" ] && seen_at=$t
    elif [ $((t - seen_at)) -ge "${KILL_AFTER_SEC:-10}" ]; then
      cli admin kill "$victim" >"$RES/forced-kill.out" 2>&1 || true
      echo "killed $victim at $(( t - started )) s, $(( t - seen_at )) s after it appeared" >"$RES/forced-kill.txt"; killed=1
    fi
  fi
  [ -f "$WORKDIR/$marker" ] && { status=done; break; }
  # nestjs-v2 phase 2: a send the daemon queued but never typed (no user record in a transcript) is not the agent's stall
  if [ -n "$undelivered" ]; then
    if change_arrived; then undelivered=""; elif [ $((t - started)) -ge "${DELIVER_WAIT:-300}" ]; then status=aborted; break; fi
  fi
  "$ISO" status 2>/dev/null | grep -q '^running' || { status=aborted; break; }
  fp=$(fingerprint)
  edited=$(find "$WORKDIR" \( -name .git -o -name node_modules \) -prune -o -type f -newer "$stamp" -print -quit 2>/dev/null)
  if [ "$fp" != "$last_fp" ] || [ -n "$edited" ]; then last_fp=$fp; last_change=$t; touch "$stamp"; fi
  [ $((t - started)) -ge $((cap * 60)) ] && { status=capped; break; }
  [ $((t - last_change)) -ge $((stall * 60)) ] && { status=stalled; break; }
done
elapsed=$(( $(now) - started ))
minutes=$(awk -v s="$elapsed" 'BEGIN { printf "%.1f", s / 60 }')
}
poll_phase

phase=1 delivered_at=0
if [ $v2 = 1 ] && [ "$status" = done ]; then
  settle
  # phase 1 is measured on a copy, so the agent's tree stays as it left it; outside $ROOT, which the suite audit reads
  snap=$(mktemp -d /tmp/collie-v2-p1.XXXXXX)
  cp -RP "$WORKDIR/." "$snap/"; rm -rf "$snap/.worktrees"
  [ $nosuite = 1 ] || "$SUITE/run.sh" "$snap" 1 >"$RES/p1-suite.json" 2>"$RES/p1-suite.err" || true
  "$nestdir/statics.sh" "$snap" >"$RES/p1-statics.json" 2>"$RES/p1-statics.err" || true
  rm -rf "$snap"
  python3 -I "$nestdir/v2/phase.py" measure 1 "$RES" "$ROOT" "$REPO" "$WORKDIR" "$shep_id" "$label" "$ROOT/refs-before.txt" done "$minutes" 0 || die "phase 1 measures failed"
  phase=2 marker=BENCH_DONE2 status=aborted minutes=0.0
  if commit_contract && send_change "$SHEP"; then
    delivered_at=$(now)
    started=$delivered_at status=running undelivered=1
    poll_phase
  else
    echo "run.sh: the change request was not delivered (see $RES/delivery.txt)" >&2
  fi
fi

# stop the agents first: only then does the suite come in. Killed terminals leave workspace.json, so record the workers first.
record_workers
[ $team = 0 ] || terminals 2>/dev/null | helper_sample "$(now)" "$shep_id" >>"$ROOT/helper-samples.txt"
kill_terminals
sleep 2
if [ $team = 1 ]; then
  drop_helper_worktrees "$WORKDIR"
  python3 -I "$nestdir/arm_s.py" collect "$ROOT" "$REPO" "$WORKDIR" "$shep_id" "$ROOT/refs-before.txt" >"$RES/arm-s.json" 2>"$RES/arm-s.err" || true
fi
if [ $nosuite = 1 ]; then : >"$RES/suites-skipped"
elif [ "$status" != aborted ]; then
  if [ -x "$SUITE/run.sh" ]; then
    cp -R "$SUITE" "$ROOT/suite"
    [ $nest = 1 ] && fx=$nestdir || fx=$here/fixtures
    [ $v2 = 0 ] || fx=$phase   # the v2 suite takes the phase instead of fixtures
    "$ROOT/suite/run.sh" "$WORKDIR" "$fx" >"$RES/suite.json" 2>"$RES/suite.err" || true
  else
    echo "suite absent: $SUITE/run.sh" >"$RES/suite.err"
  fi
fi
cli tokens list >"$RES/tokens-list.txt" 2>&1 || true
if [ $nest = 1 ]; then
  # the loop's attempt log (startedAt/endedAt: the report's real concurrency), the static measures of the tree, and for arm C
  # the Collie mentions in the transcript (count and a few clipped lines, private dir only)
  [ -d "$ROOT/attempts" ] && cp -R "$ROOT/attempts" "$RES/attempts" 2>/dev/null || true
  "$nestdir/statics.sh" "$WORKDIR" >"$RES/statics.json" 2>"$RES/statics.err" || true
  if [ $plain = 1 ]; then
    arm_c_audit "$runId" "$RES" "$WORKDIR"
    # a claude without Collie's hooks is not in the daemon's ledger: its tokens come from its own transcripts (score() reads this)
    python3 -I "$nestdir/transcript_usage.py" "$WORKDIR" >"$RES/arm-c-tokens.json" 2>/dev/null || true
  fi
fi
git -C "$WORKDIR" log --all --oneline >"$RES/git-log.txt" 2>&1 || true
git -C "$WORKDIR" status --porcelain >"$RES/git-status.txt" 2>&1 || true
load_end=$(load1)
score "$ROOT" "$WORKDIR" "$RES" "$label" "$runId" "$status" "$minutes" "$load_start" "$load_end" "$shep_id" >/dev/null
if [ $v2 = 1 ]; then
  # suite.json and statics.json are the final tree's: the measures of the last phase that ran
  cp "$RES/suite.json" "$RES/p$phase-suite.json" 2>/dev/null || true
  cp "$RES/statics.json" "$RES/p$phase-statics.json" 2>/dev/null || true
  python3 -I "$nestdir/v2/phase.py" measure "$phase" "$RES" "$ROOT" "$REPO" "$WORKDIR" "$shep_id" "$label" "$ROOT/refs-before.txt" "$status" "$minutes" "$delivered_at"
  python3 -I "$nestdir/v2/phase.py" merge "$RES"
  minutes=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["minutes"])' "$RES/result.json")
fi
echo "run $runId ($arm): $status after $minutes min, result in $RES/result.json"
