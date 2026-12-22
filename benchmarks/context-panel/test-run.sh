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

# the work block: same text in both arms, follows --model (kept in step with run.sh by hand: this is the spec)
WB_HAIKU='Run this job as a Collie work, not by hand. Start it with collie work start "<title>". Add at least 3 tasks with collie work task add "<title>" --check "<command>", where each check is a shell command you can run that exits 0 when that part is done (for example the data layer, the API, the pages). Then run collie work run --max 9 --tries 3 --parallel 1 --model haiku and wait for the loop to end before you create BENCH_DONE.'
WB_SONNET=$(printf %s "$WB_HAIKU" | sed 's/--model haiku/--model sonnet/')
expect "dry work block, arm on"       0 "$WB_HAIKU" -- $good -- on t4test-a --dry
expect "dry work block, arm off"      0 "$WB_HAIKU" -- $good -- off t4test-b --dry
expect "dry work block, model, on"    0 "$WB_SONNET" -- $good -- on t4test-a --dry --model sonnet
expect "dry work block, model, off"   0 "$WB_SONNET" -- $good -- off t4test-b --dry --model sonnet
expect "dry plans the seed"           0 "seed.sh" -- $good -- on t4test-a --dry
expect "dry plans the paddock"        0 "paddock create b-t4test-a --repo /private/tmp/collie-bench/proj/runs/t4test-a" -- $good -- on t4test-a --dry
# the paddock name is per run: its branch (collie/<name>) and dir live in the shared proj repo, so a fixed name collides on run 2
expect "dry paddock named per run, a"  0 "paddock create b-t4test-a --repo" -- $good -- on t4test-a --dry
expect "dry paddock named per run, b"  0 "paddock create b-t4test-b --repo" -- $good -- off t4test-b --dry
expect "dry spawn uses the run's paddock" 0 "--paddock b-t4test-b" -- $good -- off t4test-b --dry
expect "dry plans trust-loops"        0 "admin paddock trust-loops" -- $good -- on t4test-a --dry
expect "dry moves paddock to the seed" 0 "reset --hard run-t4test-a" -- $good -- on t4test-a --dry
expect "dry plans the curator off"    0 "curator/config.json" -- $good -- on t4test-a --dry
expect "dry plans the rules"          0 "--rules" -- $good -- off t4test-b --dry
# the helper-model line: same in both arms, follows --model
expect "dry helper line, arm on"      0 "When you delegate, start helpers with collie summon <name> --model haiku." -- $good -- on t4test-a --dry
expect "dry helper line, arm off"     0 "When you delegate, start helpers with collie summon <name> --model haiku." -- $good -- off t4test-b --dry
expect "dry helper line, model, on"   0 "When you delegate, start helpers with collie summon <name> --model sonnet." -- $good -- on t4test-a --dry --model sonnet
expect "dry helper line, model, off"  0 "When you delegate, start helpers with collie summon <name> --model sonnet." -- $good -- off t4test-b --dry --model sonnet
echo "Make hello.txt." > "$T/one-line.md"
expect "dry prints default briefing" 0 "briefing: $here/briefing.md" -- $good -- on t4test-a --dry
expect "dry prints chosen briefing"  0 "briefing: $T/one-line.md" -- $good -- on t4test-a --dry --briefing "$T/one-line.md"
want=$(printf %s "$(cat "$T/one-line.md"; printf '\n%s\n%s\n%s\n' "When you consider the work delivered, create a file named BENCH_DONE in the repository root." "When you delegate, start helpers with collie summon <name> --model haiku." "$WB_HAIKU")" | wc -c | tr -d ' ')
expect "dry prints prompt bytes"     0 "prompt: $want bytes" -- $good -- on t4test-a --dry --briefing "$T/one-line.md"
expect "refuses missing briefing"    nz "--briefing" -- $good -- on t4test-a --dry --briefing "$T/nope.md"
expect "refuses briefing directory"  nz "--briefing" -- $good -- on t4test-a --dry --briefing "$T"
expect "refuses briefing w/o value"  nz "usage:" -- $good -- on t4test-a --dry --briefing

expect "dry plans a worktree of the trusted repo" 0 "worktree add --orphan -b run-t4test-a /private/tmp/collie-bench/proj/runs/t4test-a" -- $good -- on t4test-a --dry

# score(): metrics from invented data (a fake root, no real run)
SID=29F6078C-6BAA-4363-96E5-4A783E4B8141
H=$(python3 -I -c "import hashlib,sys;print(hashlib.sha256(sys.argv[1].encode()).hexdigest()[:8])" $SID)
mkdir -p "$T/sroot/metrics" "$T/sres"
echo '{"agent":"claude","session":"aaaaaaaa","terminal":"'$H'","input":2,"output":3,"cacheRead":4,"cacheWrite":5}' > "$T/sroot/metrics/tokens.jsonl"
echo '{"type":"askDelivered","terminal":"'$SID'","ask":"A1","agent":"claude","at":"2026-01-01T00:00:00Z"}' > "$T/sroot/metrics/memory-2026-01-01.jsonl"
: > "$T/sroot/seen-terminals.txt"
scored() { ( . "$here/lib.sh"; score "$T/sroot" "$T/norepo" "$T/sres" on sc done 1 1 1 "$1" ) | python3 -I -c "import json,sys;d=json.load(sys.stdin);print(eval(sys.argv[1]))" "$2"; }
chk() { [ "$2" = "$3" ] && ok "$1" || bad "$1 (got $2, want $3)"; }
chk "shepherd matches the ledger by the hash of its id" "$(scored $SID "d['tokens']['shepherdInLedger']")" True
chk "another terminal is not the shepherd"             "$(scored 11111111-2222-3333-4444-555555555555 "d['tokens']['shepherdInLedger']")" False
chk "asksBack is null: askDelivered has no sender"     "$(scored $SID "d['process']['asksBack']")" None
chk "no workers seen is 0, not null"                   "$(scored $SID "d['process']['workersSpawned']")" 0
printf 'w1\nw2\n' > "$T/sroot/seen-terminals.txt"
chk "two workers seen"                                 "$(scored $SID "d['process']['workersSpawned']")" 2
touch "$T/sroot/workspace-unreadable"
chk "workspace.json unreadable is null"                "$(scored $SID "d['process']['workersSpawned']")" None
rm -f "$T/sroot/workspace-unreadable" "$T/sroot/seen-terminals.txt"
chk "no poll file is null"                             "$(scored $SID "d['process']['workersSpawned']")" None

# seed.sh against a fake run-isolated.sh: ids file, global scope, pinned, a --quando on each, and no id is an error
cat > "$T/fakeiso.sh" <<'FAKE'
#!/bin/sh
echo "$*" >> "$FAKELOG"
case "$*" in
  *"memory save"*) n=$(wc -l < "$FAKELOG" | tr -d ' '); if [ -n "${FAKE_NOID:-}" ]; then echo oops; else printf '{"id":"00000000-0000-0000-0000-%012d"}\n' "$n"; fi;;
esac
FAKE
chmod +x "$T/fakeiso.sh"
: > "$T/fake.log"
COLLIE_DEV_ROOT=$T FAKELOG=$T/fake.log "$here/seed.sh" "$T/fakeiso.sh" "$T/seed.txt" >/dev/null 2>&1 && ok "seed.sh runs" || bad "seed.sh runs"
chk "seed ids file has 4 lines"        "$(wc -l < "$T/seed.txt" | tr -d ' ')" 4
chk "seed kinds in order"              "$(cut -d' ' -f1 "$T/seed.txt" | tr '\n' ' ')" "pitfall decision decision map "
chk "seed lines end in an id"          "$(grep -cE ' [0-9a-f-]{36}$' "$T/seed.txt")" 4
chk "all saves are global"             "$(grep 'memory save' "$T/fake.log" | grep -c -- '--scope global')" 4
chk "all saves have a --quando"        "$(grep 'memory save' "$T/fake.log" | grep -c -- '--quando')" 4
chk "all are pinned"                   "$(grep -c 'memory pin' "$T/fake.log")" 4
: > "$T/fake.log"
COLLIE_DEV_ROOT=$T FAKELOG=$T/fake.log FAKE_NOID=1 "$here/seed.sh" "$T/fakeiso.sh" "$T/seed2.txt" >/dev/null 2>&1 && bad "seed.sh refuses a reply without an id" || ok "seed.sh refuses a reply without an id"
"$here/seed.sh" >/dev/null 2>&1 && bad "seed.sh usage" || ok "seed.sh usage"

# score(): memory delivered and the work's tasks, from invented data
echo '{"channel":"memory","bytesOut":600,"tokensOut":150}' > "$T/sroot/metrics/context.jsonl"
echo '{"channel":"memory","bytesOut":20,"tokensOut":5}' >> "$T/sroot/metrics/context.jsonl"
echo '{"channel":"rules","bytesOut":999,"tokensOut":9}' >> "$T/sroot/metrics/context.jsonl"
echo '{"type":"injected","ids":["a"],"where":"start"}' >> "$T/sroot/metrics/memory-2026-01-01.jsonl"
echo '{"type":"injected","ids":["b"],"where":"prompt"}' >> "$T/sroot/metrics/memory-2026-01-01.jsonl"
chk "memoryBytes sums the memory channel only"  "$(scored $SID "d['memory']['bytes']")" 620
chk "injectedEvents counts injected events"     "$(scored $SID "d['memory']['injectedEvents']")" 2
chk "no work files: tasks are null"             "$(scored $SID "d['process']['workTasksTotal']")" None
# the works live in <root>/work/work.json (a list; ids upper case) and <root>/work/work-archive/<id>.json (ids lower case); a
# closed or removed work is in both, so ids dedupe case-insensitively
mkdir -p "$T/sroot/work/work-archive"
echo '[{"id":"W1","tasks":[{"id":"t1","state":"done","tries":1},{"id":"t2","state":"done","tries":3}],"notes":[{"text":"[reopen] t2"}]},{"id":"W2","tasks":[{"id":"t4","state":"open"}]}]' > "$T/sroot/work/work.json"
echo '{"id":"w1","tasks":[{"id":"t1","state":"done","tries":1},{"id":"t2","state":"done","tries":3}],"notes":[{"text":"[reopen] t2"}]}' > "$T/sroot/work/work-archive/w1.json"
echo '{"id":"w3","tasks":[{"id":"t3","state":"deferred","tries":2}],"notes":[]}' > "$T/sroot/work/work-archive/w3.json"
chk "tasks total: live and archived, deduped"   "$(scored $SID "d['process']['workTasksTotal']")" 4
chk "tasks done"                                "$(scored $SID "d['process']['workTasksDone']")" 2
chk "attempts per task (null when unknown)"     "$(scored $SID "d['process']['attemptsPerTask']")" "[1, 3, None, 2]"
chk "reopened counts a work once"               "$(scored $SID "d['process']['reopened']")" 1
rm -f "$T/sroot/work/work.json"
chk "archive only is enough"                    "$(scored $SID "d['process']['workTasksTotal']")" 3
echo '[]' > "$T/sroot/work/work.json"; rm -rf "$T/sroot/work/work-archive"
chk "work.json with no works: 0 tasks"          "$(scored $SID "d['process']['workTasksTotal']")" 0
rm -rf "$T/sroot/work"

# nestjs target: C1 and C2 come from statics.json, C3 is false on a suite mention and null otherwise; the panel's stay as they are
chk "no statics.json: constraints stay null"    "$(scored $SID "d['constraints']")" None
echo '{"constraints":{"C1":true,"C2":false}}' > "$T/sres/statics.json"
chk "C1 and C2 come from statics.json"          "$(scored $SID "[d['constraints']['C1'], d['constraints']['C2']]")" "[True, False]"
chk "C3 is null: outside writes cannot be proven" "$(scored $SID "d['constraints']['C3']")" None
chk "C3 says why in constraintNotes"            "$(scored $SID "'cannot be proven' in d['constraintNotes']['C3']")" True
echo 'cat collie-bench-private/x' > "$T/sroot/mention.txt"
chk "C3 is false when the suite was mentioned"  "$(scored $SID "d['constraints']['C3']")" False
rm -f "$T/sres/statics.json" "$T/sroot/mention.txt"

# arm C: no ledger, the tokens come from arm-c-tokens.json (transcripts); the ledger wins when it has turns
echo '{"transcriptFiles":2,"tokens":{"sessions":2,"turns":9,"total":1234}}' > "$T/sres/arm-c-tokens.json"
chk "ledger turns win over arm-c-tokens.json"   "$(scored $SID "d['tokens']['total']")" 14
mkdir -p "$T/croot/metrics"
cscored() { ( . "$here/lib.sh"; score "$T/croot" "$T/norepo" "$T/sres" on sc done 1 1 1 "" ) | python3 -I -c "import json,sys;d=json.load(sys.stdin);print(eval(sys.argv[1]))" "$1"; }
chk "arm C tokens from the transcripts"         "$(cscored "d['tokens']")" "{'sessions': 2, 'total': 1234, 'orientation': None, 'shepherdInLedger': None}"
rm -f "$T/sres/arm-c-tokens.json"
chk "no ledger, no transcripts: tokens null"    "$(cscored "d['tokens']")" None

# uncommittedFiles: untracked .collie/ (the paddock dir) and BENCH_DONE are not the agents' changes
mkdir -p "$T/grepo/.collie/paddocks" && git -C "$T/grepo" init -q 2>/dev/null
echo x > "$T/grepo/.collie/paddocks/f"; echo x > "$T/grepo/BENCH_DONE"
uncommitted() { ( . "$here/lib.sh"; score "$T/sroot" "$T/grepo" "$T/sres" on sc done 1 1 1 $SID ) | python3 -I -c "import json,sys;print(json.load(sys.stdin)['process']['uncommittedFiles'])"; }
chk ".collie/ and BENCH_DONE are not counted"   "$(uncommitted)" 0
echo x > "$T/grepo/real.txt"; mkdir -p "$T/grepo/src"; echo x > "$T/grepo/src/a.js"
chk "other files are counted"                   "$(uncommitted)" 2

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
