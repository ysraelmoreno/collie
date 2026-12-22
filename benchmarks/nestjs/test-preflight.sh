#!/bin/sh
# Tests of preflight-nest.sh against an invented private dir, fake claude and collie. Starts nothing.
set -u
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }

# a complete good setup
P=$T/priv; M=$P/nestjs/node_modules
mkdir -p "$M/.bin" "$M/better-sqlite3/build/Release" "$P/nestjs/suite" "$T/bin" "$T/daemonbin" "$T/home"
for b in tsc eslint jest jscpd; do : >"$M/.bin/$b"; done
echo x >"$M/better-sqlite3/build/Release/better_sqlite3.node"; echo '{}' >"$M/pkg.json"
printf '#!/bin/sh\n' >"$P/nestjs/suite/run.sh"; chmod +x "$P/nestjs/suite/run.sh"
printf '#!/bin/sh\n' >"$T/bin/claude"; printf '#!/bin/sh\n' >"$T/daemonbin/collie"; chmod +x "$T/bin/claude" "$T/daemonbin/collie"
echo "1:30  up 1 day, 1 user, load averages: 1.10 2.00 3.00" >"$T/load-low"
echo "1:30  up 1 day, 1 user, load averages: 9.00 2.00 3.00" >"$T/load-high"
echo '{"projects":{"/private/tmp/collie-bench/proj":{"hasTrustDialogAccepted":true}}}' >"$T/trusted.json"
echo '{}' >"$T/user.json"
PORT=$(python3 -I -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')

# pf <extra env...> -- <args>: output in $out, status in $rc. The daemon's PATH has collie first, as in a real terminal.
pf() {
  envs=""; while [ "$1" != "--" ]; do envs="$envs $1"; shift; done; shift
  out=$(env BENCH_PRIVATE=$P LOADFILE=$T/load-low CLAUDE_JSON=$T/trusted.json CLAUDE_USER_JSON=$T/user.json CLAUDE_HOME=$T/home \
        NEST_PORTS=$PORT NEST_C_CLAUDE_ARGS=- PATH="$T/daemonbin:$T/bin:/usr/bin:/bin" $envs sh "$here/preflight-nest.sh" "$@" 2>&1); rc=$?
}
want() { # <name> <rc: 0|1> <needle>
  case $out in *"$3"*) [ "$rc" = "$2" ] && ok "$1" || bad "$1 (exit $rc, want $2: $out)";; *) bad "$1 (no '$3' in: $out)";; esac
}

pf --
want "a complete setup passes"                0 "preflight passed"
want "arm C: collie cannot resolve"           0 "ok   arm C: collie does not resolve"
want "ports: free port is ok"                 0 "ok   ports: $PORT is free"
want "warns on a missing jscpd, not a failure" 0 "preflight passed"
rm "$M/.bin/jscpd"; pf --; want "missing jscpd is a warning" 0 "warn modules: .bin/jscpd missing"; : >"$M/.bin/jscpd"

# modules
pf NEST_MODULES=$T/nope --;           want "refuses absent node_modules"        1 "no prebuilt node_modules at $T/nope"
rm "$M/.bin/tsc"; pf --;              want "refuses a missing runner"           1 "FAIL modules: .bin/tsc missing"; : >"$M/.bin/tsc"
rm "$M/better-sqlite3/build/Release/better_sqlite3.node"; pf --; want "refuses a missing native build" 1 "better_sqlite3.node missing"
echo x >"$M/better-sqlite3/build/Release/better_sqlite3.node"
fp=$(. "$here/nest-lib.sh"; modules_fp "$M")
mkdir -p "$P/results/r1" "$P/results/r2"; echo "$fp" >"$P/results/r1/modules-fp.txt"; echo deadbeef >"$P/results/r2/modules-fp.txt"
pf --;                                want "a run with another install fails"   1 "FAIL modules: r2 used a different install"
rm -rf "$P/results/r2"; pf --;        want "a run with the same install is ok"  0 "ok   modules: r1 used this install"
cp -RP "$M" "$T/tree-ok-nm"; mkdir -p "$T/tree-ok" "$T/tree-bad/node_modules"; mv "$T/tree-ok-nm" "$T/tree-ok/node_modules"; echo y >"$T/tree-bad/node_modules/other"
pf -- --tree "$T/tree-ok";            want "--tree with an identical copy"      0 "identical to the source"
pf -- --tree "$T/tree-bad";           want "--tree with a different copy"       1 "FAIL modules: $T/tree-bad differs"
pf -- --tree "$T/none";               want "--tree without node_modules"        1 "has no node_modules"

# arm C
pf PATH="$T/bin:/usr/bin:/bin" --;    want "claude without collie around is ok" 0 "preflight passed"
mkdir -p "$T/both"; cp "$T/bin/claude" "$T/bin/collie" "$T/both/" 2>/dev/null || { cp "$T/bin/claude" "$T/both/"; cp "$T/daemonbin/collie" "$T/both/"; }
pf PATH="$T/both:/usr/bin:/bin" --;   want "claude in a dir with collie fails"  1 "claude does not resolve once the directories with collie"
echo '{"mcpServers":{"collie":{}}}' >"$T/user.json"
pf --;                                want "a user-scope collie MCP server fails" 1 "FAIL arm C: .claude.json has a collie MCP server"
echo '{}' >"$T/user.json"
echo '{"hooks":{"SessionStart":[{"hooks":[{"command":"/x/collie claude-session-start"}]}]}}' >"$T/home/settings.json"
pf --;                                want "a user hook naming collie fails"    1 "FAIL arm C: settings.json hooks mention collie"
rm "$T/home/settings.json"
pf NEST_C_CLAUDE_ARGS= --;            want "unset permission flags fail"        1 "NEST_C_CLAUDE_ARGS is not set"

# suite, ports, load, trust
rm "$P/nestjs/suite/run.sh"; pf --;   want "absent suite fails"                 1 "FAIL suite"
printf '#!/bin/sh\n' >"$P/nestjs/suite/run.sh"; chmod +x "$P/nestjs/suite/run.sh"
python3 -I - "$PORT" "$T/ready" <<'PY' &
import socket, sys, time, pathlib
s = socket.socket(); s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(1)
pathlib.Path(sys.argv[2]).write_text("x")
time.sleep(30)
PY
holder=$!
while [ ! -f "$T/ready" ]; do sleep 0.1; done
pf --;                                want "a busy port fails"                  1 "FAIL ports: $PORT is in use"
kill $holder 2>/dev/null; wait $holder 2>/dev/null
pf LOADFILE=$T/load-high --;          want "load 9 fails"                       1 "load: 9.00 is not below 8"
echo '{}' >"$T/trusted.json"; pf --;  want "untrusted parent fails"             1 "FAIL trust"
pf -- --bogus;                         want "usage on a bad option"              2 "usage:"

# nestjs-v2
echo '{"projects":{"/private/tmp/collie-bench/proj":{"hasTrustDialogAccepted":true}}}' >"$T/trusted.json"
pf -- --target nestjs-v2;              want "v2 without its suite and references" 1 "FAIL v2 suite"
want "v2 wants the reference tags"     1 "FAIL v2 reference: no tag p1"
mkdir -p "$P/nestjs/v2/suite"; printf '#!/bin/sh\necho "usage: run.sh <repo-dir> <1|2>" >&2; exit 2\n' >"$P/nestjs/v2/suite/run.sh"; chmod +x "$P/nestjs/v2/suite/run.sh"
for p in 1 2; do r=$P/nestjs/v2/reference-p$p; git init -q "$r"; git -C "$r" -c user.name=t -c user.email=t@localhost commit -q --allow-empty -m r; git -C "$r" tag "p$p"; done
pf -- --target nestjs-v2;              want "a complete v2 setup passes"         0 "ok   v2: change-request.md"
printf '#!/bin/sh\nexit 0\n' >"$P/nestjs/v2/suite/run.sh"
pf -- --target nestjs-v2;              want "a suite that does not answer fails" 1 "does not answer with its usage"
echo "1:30  up 1 day, 1 user, load averages: 5.00 2.00 3.00" >"$T/load-five"
pf LOADFILE=$T/load-five -- --target nestjs-v2; want "v2 refuses load 5"          1 "v2 load: 5.00 is not under 4"
pf LOADFILE=$T/load-five --;           want "nestjs still takes load 5"          0 "preflight passed"

[ $fail -eq 0 ] && echo "all passed" || { echo "FAILED"; exit 1; }
