#!/bin/zsh
# Run `swift test --filter <regex>` without queueing the whole run behind one lock.
#
#   scripts/dev/test-filter.sh 'FooTests|BarTests'
#
# Building the test bundle is the slow part and cannot run twice at once in one .build, so only the build holds the
# lock. The tests themselves run with --skip-build, outside it, so several terminals can run their filters at the same
# time on the one build. Run it from the checkout whose .build you want to reuse.
#
# COLLIE_BUILD_LOCK: lock directory (default: a fixed path in $TMPDIR, shared by every caller of this script).
# COLLIE_INTERNAL=1: a build with the internal-only code (Debug Mode, Package.swift) and its tests. It flips the
# manifest's settings, so it builds in its own .build-internal with its own lock (<lock>-internal): the shared .build's
# cache stays as it is. Its first run is a cold build.
set -eu
[ $# -ge 1 ] || { echo "usage: $0 <filter regex> [swift test args]" >&2; exit 2; }
FILTER="$1"; shift
LOCK="${COLLIE_BUILD_LOCK:-${TMPDIR:-/tmp}/collie-swift-build.lock}"
SCRATCH=()
if [ "${COLLIE_INTERNAL:-}" = 1 ]; then SCRATCH=(--scratch-path .build-internal); LOCK="$LOCK-internal"; fi

busy() { pgrep -x swift-build >/dev/null || pgrep -x swift-test >/dev/null || pgrep -x swiftc >/dev/null; }
# a lock with no swift process behind it, seen twice 5 s apart, was left by a dead run: take it over
until mkdir "$LOCK" 2>/dev/null; do
  if ! busy; then sleep 5; busy || rmdir "$LOCK" 2>/dev/null || true; fi
  sleep 5
done
trap 'rmdir "$LOCK" 2>/dev/null || true' EXIT

swift build --build-tests "${SCRATCH[@]}"
rmdir "$LOCK" 2>/dev/null || true
trap - EXIT

exec swift test --skip-build "${SCRATCH[@]}" --filter "$FILTER" "$@"
