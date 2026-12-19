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
set -eu
[ $# -ge 1 ] || { echo "usage: $0 <filter regex> [swift test args]" >&2; exit 2; }
FILTER="$1"; shift
LOCK="${COLLIE_BUILD_LOCK:-${TMPDIR:-/tmp}/collie-swift-build.lock}"

busy() { pgrep -x swift-build >/dev/null || pgrep -x swift-test >/dev/null || pgrep -x swiftc >/dev/null; }
# a lock with no swift process behind it, seen twice 5 s apart, was left by a dead run: take it over
until mkdir "$LOCK" 2>/dev/null; do
  if ! busy; then sleep 5; busy || rmdir "$LOCK" 2>/dev/null || true; fi
  sleep 5
done
trap 'rmdir "$LOCK" 2>/dev/null || true' EXIT

swift build --build-tests
rmdir "$LOCK" 2>/dev/null || true
trap - EXIT

exec swift test --skip-build --filter "$FILTER" "$@"
