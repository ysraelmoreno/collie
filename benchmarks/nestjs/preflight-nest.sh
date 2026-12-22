#!/bin/sh
# preflight-nest.sh [--tree <dir>]...
#
# The design's section 10 checks that need no agent, no daemon and no network. Prints "ok", "warn" or "FAIL" per check and
# exits 1 if any FAIL. --tree <dir> (repeatable): a run's working tree whose node_modules must equal the source's.
#   modules      NEST_MODULES (default $BENCH_PRIVATE/nestjs/node_modules) exists, holds the runners the statics need, the native
#                sqlite build is there, and its fingerprint equals that of every results/*/modules-fp.txt and every --tree
#   arm C        in the environment arm C's wrapper builds (COLLIE_* dropped, PATH scrubbed): `collie` does not resolve, no
#                COLLIE variable is left, `claude` still resolves; and no hook, MCP server or plugin of the user's own Claude
#                config names Collie (those reach a plain claude whatever the terminal does)
#   suite        the hidden suite's run.sh is there and executable
#   ports        the ports the API may use are free (NEST_PORTS, default 3000)
#   also         seed, wrapper, NEST_C_CLAUDE_ARGS set, load below 8, parent repo trusted
# NEST_C_CLAUDE_ARGS for a real run: "--permission-mode acceptEdits --allowedTools Bash Edit Write Read Glob Grep"
# Env for tests: BENCH_PRIVATE, NEST_MODULES, NEST_PORTS, NEST_C_CLAUDE_ARGS, LOADFILE, CLAUDE_JSON (trust file),
# CLAUDE_HOME and CLAUDE_USER_JSON (the user's own config).
set -u
here=$(cd "$(dirname "$0")" && pwd)
. "$here/../context-panel/lib.sh"
. "$here/nest-lib.sh"
PRIV=${BENCH_PRIVATE:-$HOME/Documents/collie-bench-private}
NEST_MODULES=${NEST_MODULES:-$PRIV/nestjs/node_modules}
fail=0
ok()   { echo "ok   $1"; }
warn() { echo "warn $1"; }
bad()  { echo "FAIL $1"; fail=1; }
usage() { echo "usage: preflight-nest.sh [--target nestjs-v2] [--tree <dir>]..." >&2; exit 2; }
trees="" v2=0
while [ $# -gt 0 ]; do
  case $1 in
    --tree) [ $# -ge 2 ] || usage; trees="$trees
$2"; shift 2;;
    --target) [ "${2:-}" = nestjs-v2 ] || usage; v2=1; shift 2;;
    *) usage;;
  esac
done

# ---- modules
if [ -d "$NEST_MODULES" ]; then
  ok "modules: $NEST_MODULES present"
  for b in tsc eslint jest; do [ -e "$NEST_MODULES/.bin/$b" ] && ok "modules: .bin/$b" || bad "modules: .bin/$b missing (statics and tests need it)"; done
  [ -e "$NEST_MODULES/.bin/jscpd" ] && ok "modules: .bin/jscpd" || warn "modules: .bin/jscpd missing: duplication will be null in every arm"
  [ -f "$NEST_MODULES/better-sqlite3/build/Release/better_sqlite3.node" ] && ok "modules: better-sqlite3 native build present" || bad "modules: better-sqlite3/build/Release/better_sqlite3.node missing (the API cannot open its database)"
  src=$(modules_fp "$NEST_MODULES"); echo "     fingerprint $src"
  for f in "$PRIV"/results/*/modules-fp.txt; do
    [ -f "$f" ] || continue
    [ "$(cat "$f")" = "$src" ] && ok "modules: $(basename "$(dirname "$f")") used this install" || bad "modules: $(basename "$(dirname "$f")") used a different install ($f)"
  done
  for t in $trees; do
    if [ ! -d "$t/node_modules" ]; then bad "modules: $t has no node_modules"
    elif [ "$(modules_fp "$t/node_modules")" = "$src" ]; then ok "modules: $t identical to the source"
    else bad "modules: $t differs from the source"; fi
  done
else
  bad "modules: no prebuilt node_modules at $NEST_MODULES (set NEST_MODULES)"
fi

# ---- arm C: what the wrapper's environment resolves to
( unset_collie_env; PATH=$(scrub_path "$PATH"); export PATH
  r=$(command -v collie 2>/dev/null) && { echo "collie resolves to $r"; exit 1; }
  c=$(env | grep -i '^[^=]*collie' | sed 's/=.*//' | tr '\n' ' '); [ -z "$c" ] || { echo "variables left: $c"; exit 1; }
  command -v claude >/dev/null 2>&1 || { echo "claude no longer resolves (it lives in a directory with collie?)"; exit 2; }
  exit 0 ); rc=$?
case $rc in
  0) ok "arm C: collie does not resolve and no COLLIE variable is left after the wrapper's scrub, claude still does";;
  2) bad "arm C: claude does not resolve once the directories with collie are removed from PATH";;
  *) bad "arm C: collie is still in reach after the wrapper's scrub";;
esac
cfg=$(user_collie_config)
if [ -z "$cfg" ]; then ok "arm C: the user's own Claude config does not name Collie"
else printf '%s\n' "$cfg" | while read -r l; do echo "FAIL arm C: $l (reaches a plain claude; remove it for the run, or change the arm)"; done; fail=1; fi
[ -x "$here/arm-c-claude.sh" ] && ok "arm C: wrapper is executable" || bad "arm C: $here/arm-c-claude.sh is not executable"
[ -n "${NEST_C_CLAUDE_ARGS:-}" ] && ok "arm C: NEST_C_CLAUDE_ARGS is set (the permission flags of the plain claude)" || bad "arm C: NEST_C_CLAUDE_ARGS is not set: use NEST_C_CLAUDE_ARGS=\"--permission-mode acceptEdits --allowedTools Bash Edit Write Read Glob Grep\" (not --dangerously-skip-permissions: it shows a Bypass Permissions dialog nobody answers); \"-\" for none"

# ---- suite
[ -x "$PRIV/nestjs/suite/run.sh" ] && ok "suite: $PRIV/nestjs/suite/run.sh" || bad "suite: $PRIV/nestjs/suite/run.sh absent or not executable"

# ---- ports
for p in ${NEST_PORTS:-3000}; do
  python3 -I - "$p" <<'PY' && ok "ports: $p is free" || bad "ports: $p is in use"
import socket, sys
s = socket.socket()
try:
    s.bind(("127.0.0.1", int(sys.argv[1])))
except OSError:
    sys.exit(1)
PY
done

# ---- also
[ -f "$here/seed/package.json" ] && [ -f "$here/briefing.md" ] && [ -f "$here/contract.md" ] && ok "seed, briefing and contract are in the repo" || bad "seed, briefing or contract missing in $here"
l=$(load1); if [ -z "$l" ]; then bad "load: cannot read the 1-minute load"
elif awk -v l="$l" 'BEGIN { exit !(l >= 8) }'; then bad "load: $l is not below 8"; else ok "load: $l"; fi
trusted /private/tmp/collie-bench/proj && ok "trust: /private/tmp/collie-bench/proj accepted" || bad "trust: /private/tmp/collie-bench/proj lacks hasTrustDialogAccepted in ${CLAUDE_JSON:-$HOME/.claude.json}"

# ---- nestjs-v2
if [ $v2 = 1 ]; then
  s=$PRIV/nestjs/v2/suite/run.sh
  if [ ! -x "$s" ]; then bad "v2 suite: $s absent or not executable"
  else
    out=$("$s" 2>&1); rc=$?
    case $rc:$out in 2:*usage*) ok "v2 suite: $s answers";; *) bad "v2 suite: $s does not answer with its usage (exit $rc)";; esac
  fi
  for p in 1 2; do
    git -C "$PRIV/nestjs/v2/reference-p$p" rev-parse -q --verify "refs/tags/p$p" >/dev/null 2>&1 && ok "v2 reference: tag p$p" || bad "v2 reference: no tag p$p in $PRIV/nestjs/v2/reference-p$p"
  done
  for f in contract-v1.1.md contract-v2.md change-request.md briefing-p1.md; do
    [ -f "$here/v2/$f" ] && ok "v2: $f" || bad "v2: $here/v2/$f missing"
  done
  l=$(load1); awk -v l="${l:-99}" 'BEGIN { exit !(l < 4) }' && ok "v2 load: $l is under 4" || bad "v2 load: $l is not under 4 (the design's quiet machine)"
fi

[ $fail -eq 0 ] && echo "preflight passed" || { echo "preflight FAILED"; exit 1; }
