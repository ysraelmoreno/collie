#!/bin/sh
# Tests of run.sh's pre-flight and --dry. Starts nothing: every run here is --dry or refused before anything exists.
set -u
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"; rm -rf /tmp/collie-bench-t4test-*' EXIT
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
# expect <name> <want: 0|nz> <needle> -- <env assignments...> -- <run.sh args...>
expect() {
  name=$1 want=$2 needle=$3; shift 4
  envs=""; while [ "$1" != "--" ]; do envs="$envs $1"; shift; done; shift
  out=$(env $envs "$here/run.sh" "$@" 2>&1); rc=$?
  if [ "$want" = 0 ] && [ $rc -ne 0 ]; then bad "$name (exit $rc: $out)"; return; fi
  if [ "$want" = nz ] && [ $rc -eq 0 ]; then bad "$name (expected a refusal, got exit 0)"; return; fi
  case $out in *"$needle"*) ok "$name";; *) bad "$name (no '$needle' in: $out)";; esac
}

echo "1:30  up 1 day, 1 user, load averages: 1.10 2.00 3.00" > "$T/load-low"
echo "1:30  up 1 day, 1 user, load averages: 8.00 2.00 3.00" > "$T/load-high"
echo "1:30  up 1 day, 1 user, load averages: 7.99 9.00 9.00" > "$T/load-edge"
echo '{"projects":{"/private/tmp/collie-bench/proj":{"hasTrustDialogAccepted":true}}}' > "$T/trusted.json"
echo '{"projects":{"/private/tmp/collie-bench/proj":{"hasTrustDialogAccepted":false}}}' > "$T/untrusted.json"
echo '{"projects":{}}' > "$T/missing.json"
good="LOADFILE=$T/load-low CLAUDE_JSON=$T/trusted.json BENCH_PRIVATE=$T/priv"

# --dry prints the plan and creates nothing
expect "dry prints root"        0 "root: /tmp/collie-bench-t4test-a" -- $good -- on t4test-a --dry
expect "dry prints repo"        0 "repo: /private/tmp/collie-bench/proj/runs/t4test-a" -- $good -- on t4test-a --dry
expect "dry prints caps"        0 "cap-min: 120" -- $good -- on t4test-a --dry
expect "dry prints stall"       0 "stall-min: 15" -- $good -- on t4test-a --dry
expect "dry caps are settable"  0 "cap-min: 30" -- $good -- on t4test-a --dry --cap-min 30
expect "dry prints model"       0 "claude --model haiku" -- $good -- on t4test-a --dry
expect "dry arm off sets brake" 0 "COLLIE_CONTEXT=off" -- $good -- off t4test-b --dry
expect "dry arm on unsets brake" 0 "COLLIE_CONTEXT unset" -- $good -- on t4test-c --dry
expect "dry results dir"        0 "results: $T/priv/results/t4test-a" -- $good -- on t4test-a --dry
expect "dry tolerates no suite" 0 "suite: absent" -- $good -- on t4test-a --dry
expect "dry prompt ends with the marker line" 0 "BENCH_DONE" -- $good -- on t4test-a --dry
if [ ! -e /tmp/collie-bench-t4test-a ] && [ ! -e "$T/priv" ] && [ ! -e /private/tmp/collie-bench/proj/runs/t4test-a ]; then ok "dry creates nothing"; else bad "dry created something"; fi

echo "Make hello.txt." > "$T/one-line.md"
expect "dry prints default briefing" 0 "briefing: $here/briefing.md" -- $good -- on t4test-a --dry
expect "dry prints chosen briefing"  0 "briefing: $T/one-line.md" -- $good -- on t4test-a --dry --briefing "$T/one-line.md"
want=$(printf %s "$(cat "$T/one-line.md"; printf '\n%s\n' "When you consider the work delivered, create a file named BENCH_DONE in the repository root.")" | wc -c | tr -d ' ')
expect "dry prints prompt bytes"     0 "prompt: $want bytes" -- $good -- on t4test-a --dry --briefing "$T/one-line.md"
expect "refuses missing briefing"    nz "--briefing" -- $good -- on t4test-a --dry --briefing "$T/nope.md"
expect "refuses briefing directory"  nz "--briefing" -- $good -- on t4test-a --dry --briefing "$T"
expect "refuses briefing w/o value"  nz "usage:" -- $good -- on t4test-a --dry --briefing

expect "dry plans a worktree of the trusted repo" 0 "worktree add --orphan -b run-t4test-a /private/tmp/collie-bench/proj/runs/t4test-a" -- $good -- on t4test-a --dry

# refusals, each with its own message
expect "refuses arm"            nz "arm must be on or off" -- $good -- maybe t4test-a --dry
expect "refuses no run id"      nz "usage:" -- $good -- on
expect "refuses bad run id"     nz "run id" -- $good -- on 'a/b' --dry
expect "refuses load 8"         nz "load 8.00 is not below 8" -- LOADFILE=$T/load-high CLAUDE_JSON=$T/trusted.json BENCH_PRIVATE=$T/priv -- on t4test-a --dry
expect "accepts load 7.99"      0  "root:" -- LOADFILE=$T/load-edge CLAUDE_JSON=$T/trusted.json BENCH_PRIVATE=$T/priv -- on t4test-a --dry
expect "refuses untrusted"      nz "hasTrustDialogAccepted" -- LOADFILE=$T/load-low CLAUDE_JSON=$T/untrusted.json BENCH_PRIVATE=$T/priv -- on t4test-a --dry
expect "refuses missing trust"  nz "hasTrustDialogAccepted" -- LOADFILE=$T/load-low CLAUDE_JSON=$T/missing.json BENCH_PRIVATE=$T/priv -- on t4test-a --dry
expect "refuses no claude.json" nz "hasTrustDialogAccepted" -- LOADFILE=$T/load-low CLAUDE_JSON=$T/nope.json BENCH_PRIVATE=$T/priv -- on t4test-a --dry
mkdir -p /tmp/collie-bench-t4test-exists
expect "refuses existing root"  nz "root /tmp/collie-bench-t4test-exists already exists" -- $good -- on t4test-exists --dry
mkdir -p /tmp/collie-bench-t4test-live; sleep 30 & sp=$!; echo $sp > /tmp/collie-bench-t4test-live/collied.pid
expect "refuses live collied"   nz "a collied already listens on /tmp/collie-bench-t4test-live" -- $good -- on t4test-live --dry
kill $sp 2>/dev/null; wait $sp 2>/dev/null
expect "refuses bad option"     nz "unknown option" -- $good -- on t4test-a --dry --nope
expect "refuses bad cap"        nz "--cap-min" -- $good -- on t4test-a --dry --cap-min abc

[ $fail -eq 0 ] && echo "all passed" || { echo "FAILED"; exit 1; }
