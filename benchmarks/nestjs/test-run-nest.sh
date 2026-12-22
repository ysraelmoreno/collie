#!/bin/sh
# Tests of run.sh --target nestjs: --dry plans and the refusals that happen before anything is created. Starts nothing.
set -u
here=$(cd "$(dirname "$0")" && pwd)
RUN=$here/../context-panel/run.sh
T=$(mktemp -d); trap 'rm -rf "$T"; rm -rf /tmp/collie-bench-t5nest-*' EXIT
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
# expect <name> <want: 0|nz> <needle> -- <env...> -- <run.sh args...>
expect() {
  name=$1 want=$2 needle=$3; shift 4
  envs=""; while [ "$1" != "--" ]; do envs="$envs $1"; shift; done; shift
  out=$(env $envs "$RUN" "$@" 2>&1); rc=$?
  if [ "$want" = 0 ] && [ $rc -ne 0 ]; then bad "$name (exit $rc: $out)"; return; fi
  if [ "$want" = nz ] && [ $rc -eq 0 ]; then bad "$name (expected a refusal, got exit 0)"; return; fi
  case $out in *"$needle"*) ok "$name";; *) bad "$name (no '$needle' in: $out)";; esac
}
# reject <name> <needle> -- <env...> -- <args>: the output must NOT contain the needle
reject() {
  name=$1 needle=$2; shift 3
  envs=""; while [ "$1" != "--" ]; do envs="$envs $1"; shift; done; shift
  out=$(env $envs "$RUN" "$@" 2>&1)
  case $out in *"$needle"*) bad "$name ('$needle' found)";; *) ok "$name";; esac
}

echo "1:30  up 1 day, 1 user, load averages: 1.10 2.00 3.00" > "$T/load-low"
echo '{"projects":{"/private/tmp/collie-bench/proj":{"hasTrustDialogAccepted":true}}}' > "$T/trusted.json"
mkdir -p "$T/mods/x" "$T/empty-home/.claude"; echo a >"$T/mods/x/f"
good="LOADFILE=$T/load-low CLAUDE_JSON=$T/trusted.json BENCH_PRIVATE=$T/priv NEST_MODULES=$T/mods"
D="--target nestjs --dry"

# the plan, per arm
expect "A dry names the target and arm"   0 "target nestjs, arm A" -- $good -- A t5nest-a $D
expect "A defaults to sonnet"             0 "claude --model sonnet" -- $good -- A t5nest-a $D
expect "model is settable"                0 "claude --model haiku" -- $good -- A t5nest-a $D --model haiku
expect "A uses the nestjs briefing"       0 "briefing: $here/briefing.md" -- $good -- A t5nest-a $D
expect "A runs the brake on"              0 "COLLIE_CONTEXT unset" -- $good -- A t5nest-a $D
expect "B runs the brake off"             0 "COLLIE_CONTEXT=off" -- $good -- B t5nest-b $D
expect "A work block has --parallel 3"    0 "collie work run --max 18 --tries 3 --parallel 3 --model sonnet" -- $good -- A t5nest-a $D
expect "A has the scope instruction after the split line" 0 "so up to three are built at the same time. Give every task its own --scope with the folder globs it touches (for example src/projects/** and test/projects*)" -- $good -- A t5nest-a $D
expect "A tells it never to re-add without scope" 0 "never re-add a task without its scope." -- $good -- A t5nest-a $D
expect "B has --max 18 and the scope line"  0 "Give every task its own --scope" -- $good -- B t5nest-b $D
expect "B has --max 18"                     0 "--max 18 --tries 3 --parallel 3" -- $good -- B t5nest-b $D
reject "A has no --max 9"                   "--max 9" -- $good -- A t5nest-a $D
a_p=$(env $good "$RUN" A t5nest-a $D | sed -n '/^prompt:/,$p' | sed 's/^prompt: [0-9]* bytes/prompt/'); b_p=$(env $good "$RUN" B t5nest-b $D | sed -n '/^prompt:/,$p' | sed 's/^prompt: [0-9]* bytes/prompt/')
[ "$a_p" = "$b_p" ] && ok "A and B prompts are identical" || bad "A and B prompts differ"
reject "C has no scope line"                "--scope" -- $good NEST_C_CLAUDE_ARGS=- -- C t5nest-c $D
expect "B work block has --parallel 3"    0 "--parallel 3 --model sonnet and wait" -- $good -- B t5nest-b $D
reject "A has no --parallel 1"            "--parallel 1" -- $good -- A t5nest-a $D
expect "A has the split line"             0 "Split the independent modules among helpers" -- $good -- A t5nest-a $D
expect "B has the split line"             0 "Split the independent modules among helpers" -- $good -- B t5nest-b $D
expect "A has the helper line"            0 "collie summon <name> --model sonnet" -- $good -- A t5nest-a $D
expect "A is seeded"                      0 "seed.sh" -- $good -- A t5nest-a $D
expect "A spawns a shepherd in a paddock" 0 "--shepherd --preset claude --paddock b-t5nest-a" -- $good -- A t5nest-a $D
expect "A copies node_modules"            0 "node_modules: $T/mods (present" -- $good -- A t5nest-a $D
expect "dry says when node_modules is absent" 0 "node_modules: absent" -- $good NEST_MODULES=$T/nope -- A t5nest-a $D
expect "suite dir is the nestjs one"      0 "suite: absent ($T/priv/nestjs/suite/run.sh)" -- $good -- A t5nest-a $D

# arm C: plain terminal, nothing of Collie
expect "C dry names arm C"                0 "target nestjs, arm C" -- $good NEST_C_CLAUDE_ARGS=- -- C t5nest-c $D
expect "C is a custom command through the wrapper" 0 "--preset custom --command \"sh $here/arm-c-claude.sh sonnet" -- $good NEST_C_CLAUDE_ARGS=- -- C t5nest-c $D
reject "C has no --shepherd"              "--shepherd" -- $good NEST_C_CLAUDE_ARGS=- -- C t5nest-c $D
reject "C has no --paddock"               "--paddock" -- $good NEST_C_CLAUDE_ARGS=- -- C t5nest-c $D
reject "C is not a claude preset"         "--preset claude" -- $good NEST_C_CLAUDE_ARGS=- -- C t5nest-c $D
reject "C has no seed"                    "seed.sh /" -- $good NEST_C_CLAUDE_ARGS=- -- C t5nest-c $D
expect "C says it has no memory"          0 "arm C gets no memory" -- $good NEST_C_CLAUDE_ARGS=- -- C t5nest-c $D
reject "C has no work block"              "collie work" -- $good NEST_C_CLAUDE_ARGS=- -- C t5nest-c $D
reject "C prompt names no helpers"        "summon" -- $good NEST_C_CLAUDE_ARGS=- -- C t5nest-c $D
reject "C prompt has no split line"       "Split the independent" -- $good NEST_C_CLAUDE_ARGS=- -- C t5nest-c $D
expect "C keeps the neutral done marker"  0 "BENCH_DONE" -- $good NEST_C_CLAUDE_ARGS=- -- C t5nest-c $D
expect "C permission flags go to claude"  0 "arm-c-claude.sh sonnet $T/priv/results/t5nest-c/arm-c-prompt.md $T/priv/results/t5nest-c/arm-c --permission-mode=acceptEdits" -- $good NEST_C_CLAUDE_ARGS=--permission-mode=acceptEdits -- C t5nest-c $D
# the harness splits env words, so the value with spaces goes in through the environment of a subshell
out=$(NEST_C_CLAUDE_ARGS="--permission-mode acceptEdits --allowedTools Bash Edit Write Read Glob Grep" env $good "$RUN" C t5nest-c $D 2>&1)
case $out in *"arm-c-claude.sh sonnet $T/priv/results/t5nest-c/arm-c-prompt.md $T/priv/results/t5nest-c/arm-c --permission-mode acceptEdits --allowedTools Bash Edit Write Read Glob Grep"*) ok "C gets acceptEdits and the tool list";; *) bad "C gets acceptEdits and the tool list: $out";; esac
# the C prompt is exactly the briefing plus the marker: byte count
want=$(printf %s "$(cat "$here/briefing.md"; printf '\n%s\n' "When you consider the work delivered, create a file named BENCH_DONE in the repository root.")" | wc -c | tr -d ' ')
expect "C prompt is the briefing and the marker" 0 "prompt: $want bytes" -- $good NEST_C_CLAUDE_ARGS=- -- C t5nest-c $D
# the briefing itself names no Collie (arm C gets it verbatim)
if grep -qi collie "$here/briefing.md"; then bad "briefing.md names Collie"; else ok "briefing.md names no Collie"; fi
if [ ! -e /tmp/collie-bench-t5nest-a ] && [ ! -e "$T/priv" ]; then ok "dry creates nothing"; else bad "dry created something"; fi

# A, B, C and both panel arms print byte for byte what they printed before arm S existed (golden-dry/; the two machine paths
# are placeholders). UPDATE_GOLDEN=1 rewrites them: only when a change to those arms is meant.
root=$(cd "$here/../.." && pwd)
golden() {  # golden <name> <run.sh args...>
  g=$1; shift
  env $good NEST_C_CLAUDE_ARGS=- "$RUN" "$@" 2>&1 | sed "s|$T|@T|g; s|$root|@REPO|g" >"$T/$g.out"
  if [ -n "${UPDATE_GOLDEN:-}" ]; then mkdir -p "$here/golden-dry"; cp "$T/$g.out" "$here/golden-dry/$g.txt"; fi
  cmp -s "$T/$g.out" "$here/golden-dry/$g.txt" && ok "dry of $g is byte-identical" || bad "dry of $g changed: $(diff "$here/golden-dry/$g.txt" "$T/$g.out")"
}
golden A A t5nest-a $D
golden B B t5nest-b $D
golden C C t5nest-c $D
golden panel-on on t5nest-p --dry
golden panel-off off t5nest-q --dry

# nestjs-v2: the two-phase target, arms C and S
V="--target nestjs-v2 --dry"
golden v2-C C t5nest-c $V
golden v2-S S t5nest-s $V
expect "v2 refuses arm A"                 nz "arms C and S only" -- $good -- A t5nest-a $V
expect "v2 refuses arm B"                 nz "arms C and S only" -- $good -- B t5nest-b $V
expect "v2 refuses a real run without the v2 suite" nz "no v2 suite at $T/priv/nestjs/v2/suite/run.sh" -- $good -- S t5nest-s --target nestjs-v2
# phase 1's briefing is v1's but for the lines that name what there is to build
n=$(diff "$here/briefing.md" "$here/v2/briefing-p1.md" | grep -c '^>')
[ "$n" = 3 ] && ok "briefing-p1 differs from briefing.md in 3 lines" || bad "briefing-p1 differs in $n lines"
if grep -qi collie "$here/v2/briefing-p1.md" "$here/v2/change-request.md"; then bad "a v2 text names Collie"; else ok "the v2 texts name no Collie"; fi

# smoke overrides
printf 'toy change\n' >"$T/cr.md"
expect "v2 takes a change request"        0 "work chat send \"@solo <$T/cr.md, 10 bytes>" -- $good -- C t5nest-c $V --change-request "$T/cr.md"
expect "v2 --no-suite says so"            0 "suite: skipped (--no-suite)" -- $good -- S t5nest-s $V --no-suite
expect "refuses a missing change request" nz "is not a regular file" -- $good -- S t5nest-s $V --change-request "$T/nope.md"
expect "refuses --no-suite outside v2"    nz "nestjs-v2 only" -- $good -- A t5nest-a $D --no-suite
expect "refuses --change-request outside v2" nz "nestjs-v2 only" -- $good -- A t5nest-a $D --change-request "$T/cr.md"

# arm S: a Shepherd that delegates to summoned terminals. Same paddock, seed, rules and brake as A, no work loop.
expect "S dry names arm S"                0 "target nestjs, arm S" -- $good -- S t5nest-s $D
expect "S runs the brake on"              0 "COLLIE_CONTEXT unset" -- $good -- S t5nest-s $D
expect "S is seeded"                      0 "seed.sh" -- $good -- S t5nest-s $D
expect "S spawns a shepherd in a paddock" 0 "--shepherd --preset claude --paddock b-t5nest-s" -- $good -- S t5nest-s $D
expect "S is told it is the Shepherd"     0 "You are the Shepherd of this job" -- $good -- S t5nest-s $D
expect "S summons without --paddock"      0 "collie summon <name> --model sonnet (no --paddock)" -- $good -- S t5nest-s $D
expect "S launches all helpers at once"   0 "Then, in the same turn, summon all the helpers and send all their asks" -- $good -- S t5nest-s $D
expect "S commits the interfaces first"   0 "First, you fix the shared interfaces in one short commit on your branch" -- $good -- S t5nest-s $D
expect "S helpers do not wait for each other" 0 "Do not make helpers wait for each other." -- $good -- S t5nest-s $D
expect "S runs up to 6 at once"           0 "as many helpers at the same time as makes sense, at most 6 alive at once" -- $good -- S t5nest-s $D
reject "S is not told foundation first"   "foundation first" -- $good -- S t5nest-s $D
reject "S leaves no helper count to taste" "is your choice" -- $good -- S t5nest-s $D
expect "S has the cap of 6"               0 "never more than 6 in total unless you dismiss one first" -- $good -- S t5nest-s $D
expect "S asks typed and without waiting" 0 "collie ask <name> --no-wait --objective" -- $good -- S t5nest-s $D
expect "S helpers get their own worktree" 0 "git worktree add .worktrees/<name> -b helper/<name>" -- $good -- S t5nest-s $D
expect "S follows --model"                0 "collie summon <name> --model haiku (no --paddock)" -- $good -- S t5nest-s $D --model haiku
expect "S counts any terminal in the stall clock" 0 "transcripts of every terminal" -- $good -- S t5nest-s $D
reject "S has no work loop"               "collie work" -- $good -- S t5nest-s $D
reject "S has no split-into-tasks line"   "--scope" -- $good -- S t5nest-s $D
expect "refuses S with kill-first"        nz "not in arm C or S" -- $good -- S t5nest-s $D --kill-first-attempt
expect "refuses arm S for the panel"      nz "arm must be on or off" -- $good -- S t5nest-s --dry

# the poll's helper sample: every terminal but the run's Shepherd, a sub-Shepherd included
. "$here/nest-lib.sh"
printf 'S1 shepherd 1\nH1 auth 0\nH2 sub 1\n' | helper_sample 100 S1 >"$T/samples"
[ "$(cat "$T/samples")" = "$(printf '100 H1 auth\n100 H2 sub')" ] && ok "sample holds the helpers only" || bad "sample: $(cat "$T/samples")"
printf '' | helper_sample 101 S1 >"$T/samples"
[ ! -s "$T/samples" ] && ok "no helper, no line" || bad "empty sample: $(cat "$T/samples")"

# leftover helper worktrees leave the tree before it is scored; their branches and a worktree outside .worktrees stay
g() { git -C "$T/w" -c user.name=t -c user.email=t@localhost "$@"; }
mkdir "$T/w"; g init -q; g commit -q --allow-empty -m seed
W=$(cd "$T/w" && pwd -P)
g worktree add -q "$W/.worktrees/auth" -b helper/auth; echo x >"$W/.worktrees/auth/uncommitted"
g worktree add -q "$T/elsewhere" -b other
drop_helper_worktrees "$W"
[ ! -e "$W/.worktrees" ] && ok "helper worktrees removed" || bad "helper worktrees left"
g rev-parse -q --verify helper/auth >/dev/null && ok "helper branch stays" || bad "helper branch gone"
[ -d "$T/elsewhere" ] && ok "a worktree outside .worktrees is not touched" || bad "removed another worktree"

# refusals before anything exists
expect "refuses arm on for nestjs"        nz "arm must be A, B or C" -- $good -- on t5nest-a $D
expect "refuses arm A for the panel"      nz "arm must be on or off" -- $good -- A t5nest-a --dry
expect "refuses a bad target"             nz "--target must be panel or nestjs" -- $good -- A t5nest-a --target nope --dry
expect "refuses without node_modules"     nz "no prebuilt node_modules at $T/nope" -- $good NEST_MODULES=$T/nope -- A t5nest-a --target nestjs
expect "refuses C without permission flags" nz "NEST_C_CLAUDE_ARGS" -- $good -- C t5nest-c --target nestjs
expect "refuses C with kill-first"        nz "not in arm C" -- $good NEST_C_CLAUDE_ARGS=- -- C t5nest-c $D --kill-first-attempt
mkdir -p "$T/h"; echo '{"mcpServers":{"collie":{}}}' >"$T/cj-collie.json"
expect "refuses C with a user-scope collie" nz "arm C is not clean" -- $good NEST_C_CLAUDE_ARGS=- CLAUDE_HOME=$T/h CLAUDE_USER_JSON=$T/cj-collie.json -- C t5nest-c --target nestjs
if [ ! -e /tmp/collie-bench-t5nest-a ] && [ ! -e /tmp/collie-bench-t5nest-c ] && [ ! -e "$T/priv" ]; then ok "refusals create nothing"; else bad "a refusal created something"; fi

[ $fail -eq 0 ] && echo "all passed" || { echo "FAILED"; exit 1; }
