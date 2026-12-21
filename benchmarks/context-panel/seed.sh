#!/bin/sh
# seed.sh <run-isolated.sh> <seed.txt>
#
# Saves the same four invented memories, global scope and pinned, into the isolated daemon that <run-isolated.sh> drives
# (COLLIE_DEV_ROOT in the environment), and writes "<kind> <subject> <id>" per line to <seed.txt>. Global scope on purpose:
# a repo store would put .collie/memory into the run repo and show up in its working tree. Pinned, so each one is injected
# in full at session start and not only as a title. Same text in both arms: the arms differ in the context brake only.
set -eu
[ $# -eq 2 ] || { echo "usage: seed.sh <run-isolated.sh> <seed.txt>" >&2; exit 2; }
iso=$1 out=$2
# The CLI sends its cwd and a memory command without --repo uses that cwd's repo: from the checkout that would be the
# developer's own memory. The daemon's root is no git repo, so a pin there finds the global store.
cd "${COLLIE_DEV_ROOT:-$PWD}"
: >"$out"

# save <kind> <subject> <title> <quando> <body> [path]
save() {
  if [ -n "${6:-}" ]; then js=$("$iso" cli --json memory save --kind "$1" --subject "$2" --title "$3" --scope global --quando "$4" --path "$6" "$5")
  else js=$("$iso" cli --json memory save --kind "$1" --subject "$2" --title "$3" --scope global --quando "$4" "$5"); fi
  id=$(printf '%s' "$js" | python3 -I -c 'import json,sys; print(json.loads(sys.stdin.read().strip().splitlines()[-1])["id"])') \
    || { echo "seed.sh: no id in the reply for $2" >&2; exit 1; }
  "$iso" cli memory pin "$id" >/dev/null
  echo "$1 $2 $id" >>"$out"
}

save pitfall timestamps-with-offset \
  "Timestamps with an offset are converted to UTC before they are compared or sorted" \
  "comparing, sorting or grouping timestamps that carry a UTC offset" \
  "Two instants written with different offsets look different as text. Parse each one, convert it to UTC, then compare or sort; sorting the raw strings puts a +02:00 event ahead of an earlier -05:00 one."
save decision ui-text-one-file \
  "All text shown to a person lives in one strings file" \
  "adding or changing a label, heading or message on a page" \
  "Labels, headings and messages are read from a single strings file by key. Pages hold no literal text, so a wording change touches one file."
save decision list-shape \
  "A list endpoint answers with an object whose items array holds the rows" \
  "writing or reading an endpoint that returns a collection" \
  "Never a bare array: the rows go in items and the counts sit beside it, so a field can be added later without breaking callers."
save map fixtures-dir \
  "Sample data for tests and demos is in fixtures/" \
  "needing sample records for a test, a demo or a quick check" \
  "Read the files in fixtures/ instead of inventing records; they are read-only." fixtures/
