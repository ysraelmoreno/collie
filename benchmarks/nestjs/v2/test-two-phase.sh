#!/bin/sh
# Tests of what run.sh --target nestjs-v2 does between and after the phases, with a fake `collie` and made-up transcripts.
# No daemon, no agent.
set -u
nestdir=$(cd "$(dirname "$0")/.." && pwd)
T=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
eq()  { [ "$2" = "$3" ] && ok "$1" || bad "$1: got '$2', want '$3'"; }

export CLAUDE_PROJECTS="$T/projects"
REPO=$T/repo WORKDIR=$T/work RES=$T/res ROOT=$T/root
mkdir -p "$REPO" "$WORKDIR" "$RES" "$ROOT/metrics" "$CLAUDE_PROJECTS"
now() { date +%s; }
# the fake daemon's CLI: refuses (queued false) the first $REFUSE sends, then records what it was asked to type
cli() {
  printf '%s\n' "$@" >"$T/cli-args"
  n=$(cat "$T/sends" 2>/dev/null || echo 0); echo $((n + 1)) >"$T/sends"
  if [ "$n" -lt "${REFUSE:-0}" ]; then echo '{"messageId":"m","queued":false}'; else echo '{"messageId":"m","queued" : true}'; fi
}
. "$nestdir/v2/two-phase.sh"

# ---- delivery
REFUSE=2 SEND_RETRY_SEC=0
send_change solo && ok "sent after two refusals" || bad "send failed"
eq "three tries" "$(cat "$T/sends")" 3
eq "the command" "$(sed -n '1,4p' "$T/cli-args" | tr '\n' ' ')" "--json work chat send "
eq "addressed by name, first line" "$(sed -n 5p "$T/cli-args")" "@solo Change request: Tasklane for more than one company"
eq "the whole message follows" "$(tail -1 "$T/cli-args")" "$(tail -1 "$nestdir/v2/change-request.md")"
rm "$T/sends"; REFUSE=99 SEND_TRIES=3
send_change solo && bad "a send never queued must fail" || ok "gives up when never queued"
eq "after SEND_TRIES" "$(cat "$T/sends")" 3

rm -f "$T/sends"; REFUSE=0; printf 'toy change\n' >"$T/cr.md"; CHANGE=$T/cr.md
send_change solo && eq "CHANGE overrides the message" "$(sed -n 5p "$T/cli-args")" "@solo toy change"
unset CHANGE

# ---- the contract commit takes contract.md only
g() { git -C "$WORKDIR" -c user.name=t -c user.email=t@localhost "$@"; }
g init -q; echo v1 >"$WORKDIR/contract.md"; g add -A; g commit -q -m seed
echo dirty >"$WORKDIR/BENCH_DONE"; echo wip >"$WORKDIR/wip"; g add wip
commit_contract && ok "contract committed" || bad "commit failed"
eq "message" "$(g log -1 --format=%s)" "contract v2"
eq "only contract.md" "$(g show --name-only --format= HEAD)" "contract.md"
cmp -s "$WORKDIR/contract.md" "$nestdir/v2/contract-v2.md" && ok "it is contract v2" || bad "contract.md is not v2"
eq "the agent's staged file stays staged" "$(g diff --cached --name-only)" wip

# ---- arrival: only a user record of a main session counts
enc() { printf %s "$1" | sed 's/[^A-Za-z0-9]/-/g'; }
D=$CLAUDE_PROJECTS/$(enc "$WORKDIR"); mkdir -p "$D/s1/subagents"
usage() { printf '{"type":"assistant","cwd":"%s","sessionId":"%s","message":{"id":"%s","usage":{"input_tokens":%s,"output_tokens":1,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}\n' "$WORKDIR" "$1" "$2" "$3"; }
mark() { printf '{"type":"system","subtype":"compact_boundary","cwd":"%s","sessionId":"%s","uuid":"%s"}\n' "$WORKDIR" "$1" "$2"; }
{ usage s1 a 10; mark s1 c1; } >"$D/s1.jsonl"
printf '{"type":"assistant","cwd":"%s","message":{"content":"Change request: Tasklane for more than one company"}}\n' "$WORKDIR" >>"$D/s1.jsonl"
change_arrived && bad "the agent's own words counted as delivery" || ok "not arrived yet"

# ---- settle returns once nothing grows
SETTLE_SEC=1 SETTLE_TICK=1 SETTLE_MAX=20
t0=$(now); settle; [ $(($(now) - t0)) -lt 10 ] && ok "settle returns when quiet" || bad "settle did not return"

# ---- per-phase measures: phase 2 is the cumulative numbers minus phase 1's
suite() { printf '{"passed":%s,"total":3,"checks":[{"id":"a","pass":true,"tag":"regression"},{"id":"b","pass":%s,"tag":"new"},{"id":"c","pass":true,"tag":"tenancy"}]}' "$1" "$2"; }
suite 3 true >"$RES/p1-suite.json"; suite 2 false >"$RES/p2-suite.json"
echo '{"constraints":{"C1":true,"C2":true}}' >"$RES/p1-statics.json"
measure() { python3 -I "$nestdir/v2/phase.py" measure "$1" "$RES" "$ROOT" "$REPO" "$WORKDIR" shep "$2" "$T/no-refs" done "$3" 0; }
measure 1 C 2.0 && ok "phase 1 measured" || bad "phase 1 failed"
printf '{"type":"user","cwd":"%s","sessionId":"s1","message":{"content":"Change request: Tasklane for more than one company\\n..."}}\n' "$WORKDIR" >>"$D/s1.jsonl"
change_arrived && ok "arrived" || bad "delivery not seen"
{ usage s1 b 100; mark s1 c2; mark s1 c3; } >>"$D/s1.jsonl"
usage s2 z 5 >"$D/s1/subagents/agent.jsonl"
measure 2 C 3.5 && ok "phase 2 measured" || bad "phase 2 failed"
echo '{"arm":"C","tokens":{"total":1,"sessions":1},"process":{"commits":4}}' >"$RES/result.json"
python3 -I "$nestdir/v2/phase.py" merge "$RES" && ok "merged" || bad "merge failed"
q() { python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); print(eval(sys.argv[2], {}, {"r": r}))' "$RES/result.json" "$1"; }
eq "phase 1 tokens"      "$(q 'r["phase1"]["tokens"]["total"]')" 11
eq "phase 2 tokens"      "$(q 'r["phase2"]["tokens"]["total"]')" 107
eq "total tokens"        "$(q 'r["total"]["tokens"]["total"], r["tokens"]["total"], r["tokens"]["sessions"]')" "(118, 118, 2)"
eq "compactions"         "$(q 'r["phase1"]["contextEvents"]["compactions"], r["phase2"]["contextEvents"]["compactions"], r["total"]["contextEvents"]["compactions"]')" "(1, 2, 3)"
eq "one main session"    "$(q 'r["total"]["contextEvents"]["mainSessions"]')" 1
eq "minutes"             "$(q 'r["minutes"], r["phase2"]["minutes"]')" "(5.5, 3.5)"
eq "suite groups"        "$(q 'r["phase2"]["suite"]["regression"], r["phase2"]["suite"]["new"]["passed"], r["phase2"]["suite"]["failedIds"]')" "({'passed': 1, 'total': 1}, 0, ['b'])"
eq "harness commit out"  "$(q 'r["process"]["commits"]')" 3

eq "suites not skipped"  "$(q '"suitesSkipped" in r')" False
: >"$RES/suites-skipped"; python3 -I "$nestdir/v2/phase.py" merge "$RES"
eq "suites skipped said"  "$(q 'r["suitesSkipped"]')" True

# arm S: the main session is the one the ledger books to the Shepherd; a helper's compaction is not it
key() { printf %s "$1" | shasum -a 256 | cut -c1-8; }
printf '{"terminal":"%s","session":"%s","at":1,"input":1}\n' "$(key shep)" "$(key s1)" >"$ROOT/metrics/tokens.jsonl"
{ usage h1 h 1; mark h1 c9; } >"$D/h1.jsonl"
measure 1 S 2.0 && ok "arm S measured" || bad "arm S failed"
eq "shepherd's compactions only" "$(python3 -I -c 'import json,sys; p=json.load(open(sys.argv[1])); print(p["contextEvents"], "delegation" in p)' "$RES/phase1.json")" "{'compactions': 3, 'mainSessions': 1} True"

[ $fail -eq 0 ] && echo "all passed" || { echo "FAILED"; exit 1; }
