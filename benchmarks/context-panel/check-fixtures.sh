#!/bin/sh
# Checks that make-fixtures.py is deterministic and the fixtures have the agreed shape.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
a=$(mktemp -d); b=$(mktemp -d)
trap 'rm -rf "$a" "$b"' EXIT
python3 "$here/make-fixtures.py" --seed 7 --out "$a"
python3 "$here/make-fixtures.py" --seed 7 --out "$b"
for f in terminals works tokens; do
  cmp -s "$a/$f.json" "$b/$f.json" || { echo "FAIL: $f.json differs between two runs with the same seed"; exit 1; }
done
if [ -d "$here/fixtures" ]; then
  for f in terminals works tokens; do
    cmp -s "$a/$f.json" "$here/fixtures/$f.json" || { echo "FAIL: committed fixtures/$f.json is not what --seed 7 produces"; exit 1; }
  done
fi
python3 -I - "$a" <<'PY'
import json, re, sys
d = sys.argv[1]
load = lambda n: json.load(open(f"{d}/{n}.json", encoding="utf-8"))
t, w, k = load("terminals"), load("works"), load("tokens")
iso = re.compile(r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$")
off = re.compile(r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d[+-]\d\d:\d\d$")
from datetime import datetime
def fail(m): print("FAIL:", m); sys.exit(1)
def parse(v): return datetime.fromisoformat(v[:-1] + "+00:00" if v.endswith("Z") else v)
if len(t) != 60: fail(f"terminals {len(t)} != 60")
if len(w) != 25: fail(f"works {len(w)} != 25")
if len(k) != 90: fail(f"token days {len(k)} != 90")
stamps = []
def walk(o):
    if isinstance(o, dict):
        for key, v in o.items():
            if key in ("createdAt", "updatedAt"):
                stamps.append((key, v))
            walk(v)
    elif isinstance(o, list):
        for v in o: walk(v)
walk(t); walk(w)
for x in k:
    if not (isinstance(x["date"], str) and iso.match(x["date"]) and x["date"].endswith("T00:00:00Z")): fail(f"token date {x['date']!r} is not UTC midnight Z")
withoff = 0
for key, v in stamps:
    if not isinstance(v, str): fail(f"{key}={v!r} is not a string")
    if off.match(v): withoff += 1
    elif not iso.match(v): fail(f"{key}={v!r} is neither UTC Z nor an offset ISO 8601")
    parse(v)  # raises if invalid
ratio = withoff / len(stamps)
if not 0.10 <= ratio <= 0.20: fail(f"{withoff}/{len(stamps)} = {ratio:.1%} timestamps carry an offset, want 10-20%")
for rows in (t, w):
    for x in rows:
        if parse(x["updatedAt"]) < parse(x["createdAt"]): fail(f"{x['id']} updatedAt before createdAt")
if len({x["id"] for x in t}) != 60: fail("terminal ids not unique")
if len({x["date"] for x in k}) != 90: fail("token days not unique")
if {x["status"] for x in t} != {"running", "idle", "stopped", "failed"}: fail("terminal statuses incomplete")
if {x["state"] for x in w} != {"planned", "active", "done", "blocked"}: fail("work states incomplete")
print(f"OK terminals=60 works=25 tokenDays=90 timestamps={len(stamps)} withOffset={withoff} ({ratio:.1%}) deterministic")
PY
