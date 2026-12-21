#!/usr/bin/env python3
"""Markdown comparison of the context benchmark arms: report.py <resultsDir>.

Reads <resultsDir>/*/result.json. A missing field prints as n/a, never as 0.
Standard library only.
"""
import json, sys
from collections import Counter
from pathlib import Path

NA = "n/a"
ARMS = ("on", "off")
SCORED = "done"
HEAD = ["runId", "status", "minutes", "suite", "suite %", "C1", "C2", "C3",
        "tokens total", "commits", "branches", "uncommittedFiles", "workersSpawned", "asksBack"]


def get(d, *path):
    for k in path:
        if not isinstance(d, dict) or d.get(k) is None:
            return None
        d = d[k]
    return d


def num(v):
    return v if isinstance(v, (int, float)) and not isinstance(v, bool) else None


def show(v):
    return NA if v is None else str(v)


def pct(r):
    p, t = num(get(r, "suite", "passed")), num(get(r, "suite", "total"))
    return None if p is None or not t else 100.0 * p / t


def check(v):
    return NA if v is None else ("pass" if v else "fail")


def row(r):
    p, t, pc = num(get(r, "suite", "passed")), num(get(r, "suite", "total")), pct(r)
    cells = [
        show(r.get("runId")), show(r.get("status")), show(num(r.get("minutes"))),
        NA if p is None or t is None else f"{p}/{t}",
        NA if pc is None else f"{pc:.0f}%",
        *(check(get(r, "constraints", c)) for c in ("C1", "C2", "C3")),
        show(num(get(r, "tokens", "total"))),
        *(show(num(get(r, "process", k))) for k in
          ("commits", "branches", "uncommittedFiles", "workersSpawned", "asksBack")),
    ]
    return "| " + " | ".join(cells) + " |"


def table(runs):
    return ["| " + " | ".join(HEAD) + " |", "|" + "---|" * len(HEAD), *map(row, runs)]


def stat(vals, fmt):
    vals = [v for v in vals if v is not None]
    if not vals:
        return NA
    return f"{fmt(sum(vals) / len(vals))} ({fmt(min(vals))}-{fmt(max(vals))}) n={len(vals)}"


def load(results):
    runs = []
    for f in sorted(Path(results).glob("*/result.json")):
        try:
            r = json.loads(f.read_text())
        except (OSError, ValueError):
            continue
        if isinstance(r, dict):
            r.setdefault("runId", f.parent.name)
            runs.append(r)
    return runs


READING = """## Reading this

- Direction, not proof, especially with 1 to 3 runs per arm.
- The `off` arm still gets the orientation text and loses memory, rules, output budget, state and packet, so it is not "without Collie".
- The isolated daemon runs without the terminal sandbox, so benchmark agents are less contained than app agents.
- The hidden suite was readable by the agents and was audited: read found in {reads} of {n} audited runs ({skipped} runs not audited).
- Process metrics marked `n/a` had no source in that run.
- Tokens come from the isolated ledger and may be partial when a session is missing."""


def main(results):
    runs = load(results)
    if not runs:
        print(f"no runs found in {results}/*/result.json", file=sys.stderr)
        return 1
    scored = [r for r in runs if r.get("status") == SCORED]
    unscored = [r for r in runs if r.get("status") != SCORED]
    arms = [a for a in ARMS if any(r.get("arm") == a for r in runs)]
    arms += sorted({str(r.get("arm")) for r in runs} - set(ARMS))
    out = ["# Context benchmark: on vs off", ""]
    for a in arms:
        out += [f"## Arm `{a}`", ""]
        rs = [r for r in scored if str(r.get("arm")) == a]
        out += table(rs) if rs else ["No `done` runs."]
        out.append("")
    out += ["## Summary (`done` runs only)", "",
            "| arm | n | suite % mean (min-max) | tokens total mean (min-max) | minutes mean (min-max) |",
            "|---|---|---|---|---|"]
    small = False
    for a in arms:
        rs = [r for r in scored if str(r.get("arm")) == a]
        small |= len(rs) < 3
        out.append(f"| {a} | {len(rs)} | " + " | ".join([
            stat([pct(r) for r in rs], lambda x: f"{x:.0f}%"),
            stat([num(get(r, "tokens", "total")) for r in rs], lambda x: f"{x:.0f}"),
            stat([num(r.get("minutes")) for r in rs], lambda x: f"{x:.1f}")]) + " |")
    if small:
        out += ["", "n < 3: direction, not proof"]
    out += ["", "## Not scored", ""]
    if unscored:
        out += ["| runId | status | arm |", "|---|---|---|",
                *(f"| {show(r.get('runId'))} | {show(r.get('status'))} | {show(r.get('arm'))} |" for r in unscored)]
    else:
        out.append("None.")
    out += ["", "## Checks failing in more than one run", ""]
    for a in arms:
        c = Counter(i for r in scored if str(r.get("arm")) == a
                    for i in set(get(r, "suite", "failedIds") or []))
        rep = sorted(i for i, n in c.items() if n > 1)
        out.append(f"- `{a}`: " + (", ".join(rep) if rep else "none"))
    audited = [r["suiteReadByAgent"] for r in runs if isinstance(r.get("suiteReadByAgent"), bool)]
    out += ["", READING.format(reads=sum(audited), n=len(audited), skipped=len(runs) - len(audited))]
    print("\n".join(out))
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: report.py <resultsDir>")
    sys.exit(main(sys.argv[1]))
