#!/usr/bin/awk -f
# swift-testing event stream (v0, one JSON object per line) -> "testID<TAB>seconds" per test function, testStarted to
# testEnded by testID ("absolute" instant). Suites (ids without "(") are left out. Used by run-tests.sh and
# update-durations.sh. ponytail: regex over the JSON line, not a parser; the v0 lines are flat enough for it.
function field(re,   m) { if (match($0, re)) { m = substr($0, RSTART, RLENGTH); sub(/^"[^"]*":"?/, "", m); sub(/"$/, "", m); return m }; return "" }
/"kind":"test(Started|Ended)"/ {
    id = field("\"testID\":\"[^\"]*\""); gsub(/\\\//, "/", id)
    if (id !~ /\)\//) next
    t = field("\"absolute\":[0-9.eE+-]+") + 0
    if ($0 ~ /"kind":"testStarted"/) start[id] = t
    else if (id in start) { printf "%s\t%.3f\n", id, t - start[id]; delete start[id] }
}
