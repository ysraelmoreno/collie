#!/bin/bash
# Fails when a binary carries internal-only code (Debug Mode, #27: compiled in only with COLLIE_INTERNAL=1, Package.swift).
# The release runs it on the bundle's collied, collie and the app (Contents/MacOS/Collie) before anything is published.
#   scripts/ci/check-no-internal.sh <binary>...
set -euo pipefail
[ $# -ge 1 ] || { echo "usage: $0 <binary>..." >&2; exit 2; }
[ -z "${COLLIE_INTERNAL:-}" ] || { echo "check-no-internal: COLLIE_INTERNAL is set in a release environment" >&2; exit 1; }
# markers: a debug.* command name, the runtime switch, the recorder's and the gate's type names (Swift metadata), and
# the app panel's type names and badge; agent access (#27): debug.why and debug.baseline, their schemas and types, record attribution
MARKERS='debug\.status|debug\.spans|debug\.why|collie\.debug\.why|DebugWhy|DebugBottleneck|debug\.baseline|collie\.debug\.baseline|DebugBaseline|startedBy|exportedBy|COLLIE_DEBUG|DebugRecorder|DebugGate|DebugSampler|DebugPanelModel|DebugDrawerHost|DebugEnginesMap|INTERNAL BUILD'
rc=0
for b in "$@"; do
  [ -f "$b" ] || { echo "check-no-internal: $b: no such file" >&2; rc=1; continue; }
  hits="$(strings -a "$b" | grep -E "$MARKERS" | sort -u || true)"   # no head: SIGPIPE under pipefail would hide a hit
  if [ -n "$hits" ]; then
    echo "check-no-internal: $b carries internal code:" >&2; printf '%s\n' "$hits" | sed -n '1,5s/^/  /p' >&2; rc=1
  fi
done
[ $rc = 0 ] && echo "check-no-internal: ok ($#)"
exit $rc
