#!/usr/bin/env python3
"""Side-by-side markdown report of the NestJS benchmark arms: report-nest.py <resultsDir>.

Reads <resultsDir>/<runId>/result.json (run.sh --target nestjs) and, beside it, suite.json, statics.json, attempts/*.jsonl and
arm-c-audit.json. One row per measure, one column per arm (A, B, C, S); several runs in an arm show as min / median / max (n=k).
A missing source prints n/a, never 0. No money and no composite score: the columns are the result. Standard library only.
"""
import json, re, statistics, sys
from collections import Counter
from datetime import datetime, timezone
from pathlib import Path

NA = "n/a"
ARMS = ("A", "B", "C", "S")
NOT_SCORED = {"aborted"}   # capped and stalled runs are still scored, as run.sh says


def get(d, *path):
    for k in path:
        if not isinstance(d, dict) or d.get(k) is None:
            return None
        d = d[k]
    return d


def num(v):
    return v if isinstance(v, (int, float)) and not isinstance(v, bool) else None


def read_json(p):
    try:
        return json.loads(Path(p).read_text())
    except (OSError, ValueError):
        return None


def when(s):
    """ISO 8601 (with or without fraction, Z or offset) to epoch seconds, or None."""
    if not isinstance(s, str):
        return None
    s = re.sub(r"(\.\d{6})\d+", r"\1", s.replace("Z", "+00:00"))
    try:
        d = datetime.fromisoformat(s)
    except ValueError:
        return None
    return (d if d.tzinfo else d.replace(tzinfo=timezone.utc)).timestamp()


def intervals(attempts_dir):
    out = []
    for f in sorted(Path(attempts_dir).glob("*.jsonl")):
        for line in f.read_text(errors="replace").splitlines():
            try:
                r = json.loads(line)
            except ValueError:
                continue
            a, b = when(r.get("startedAt")), when(r.get("endedAt"))
            if a is not None and b is not None and b >= a:
                out.append((a, b))
    return out


def concurrent_minutes(ivs):
    """Minutes during which 2 or more attempts overlap (a sweep over the start and end events)."""
    ev = sorted([(a, 1) for a, _ in ivs] + [(b, -1) for _, b in ivs], key=lambda e: (e[0], e[1]))
    open_, last, total = 0, None, 0.0
    for t, d in ev:
        if open_ >= 2 and last is not None:
            total += t - last
        open_ += d
        last = t
    return round(total / 60, 1)


def module_of(check):
    m = check.get("module")
    return m if isinstance(m, str) and m else re.split(r"[-.:/]", str(check.get("id", "")), 1)[0]


def measures(rdir, r):
    """metric name -> number or None, for one run."""
    m = {}
    suite = read_json(rdir / "suite.json") or {}
    checks = suite.get("checks") if isinstance(suite.get("checks"), list) else []
    passed, total = num(get(r, "suite", "passed")), num(get(r, "suite", "total"))
    m["suite passed"], m["suite total"] = passed, total
    mods = {}
    for c in checks:
        k = module_of(c)
        if re.fullmatch(r"C\d", k):   # the contract constraints are reported on their own
            continue
        p, t = mods.get(k, (0, 0))
        mods[k] = (p + (1 if c.get("pass") else 0), t + 1)
    for k, (p, t) in mods.items():
        m[f"suite {k}"], m[f"suite {k} total"] = p, t
    for k in ("C1", "C2", "C3"):
        v = get(r, "constraints", k)
        m[f"constraint {k}"] = None if v is None else int(bool(v))
    st = read_json(rdir / "statics.json") or {}
    m["tsc errors"] = num(get(st, "tsc", "errors"))
    m["eslint errors"], m["eslint warnings"] = num(get(st, "eslint", "errors")), num(get(st, "eslint", "warnings"))
    v = get(st, "tests", "pass")
    m["own tests pass"] = None if v is None else int(bool(v))
    m["line coverage %"], m["branch coverage %"] = num(get(st, "tests", "linesPct")), num(get(st, "tests", "branchesPct"))
    m["complexity max"], m["complexity mean"] = num(get(st, "complexity", "max")), num(get(st, "complexity", "mean"))
    m["duplication %"] = num(get(st, "jscpd", "percent"))
    v = get(st, "boundaries", "ok")
    m["boundaries clean"] = None if v is None else int(bool(v))
    m["wall minutes"] = num(r.get("minutes"))
    tok = num(get(r, "tokens", "total"))
    m["tokens total"] = tok
    m["tokens per passed check"] = round(tok / passed) if tok is not None and passed else None
    m["workers"] = num(get(r, "process", "workersSpawned"))
    m["tasks"], m["tasks done"] = num(get(r, "process", "workTasksTotal")), num(get(r, "process", "workTasksDone"))
    att = get(r, "process", "attemptsPerTask")
    known = [a for a in att if num(a) is not None] if isinstance(att, list) else None
    m["attempts"] = sum(known) if known else None
    m["retries (attempts above 1)"] = sum(max(a - 1, 0) for a in known) if known else None
    ivs = intervals(rdir / "attempts") if (rdir / "attempts").is_dir() else None
    m["real concurrency (min with 2+ attempts)"] = concurrent_minutes(ivs) if ivs else None
    m["Collie mentions in the transcript"] = num(get(read_json(rdir / "arm-c-audit.json"), "collieMentions"))
    # arm S (result.json "delegation", from arm_s.py); n/a in the loop arms
    d = r.get("delegation") if isinstance(r.get("delegation"), dict) else {}
    for name, key in SHEPHERD_ROWS:
        m[name] = num(d.get(key))
    v = d.get("helperCapExceeded")
    m["cap of 6 exceeded (1 = yes)"] = None if v is None else int(bool(v))
    b = d.get("helperBranchCommits")
    m["helper branches"] = len(b) if isinstance(b, dict) else None
    m["commits on helper branches"] = sum(b.values()) if isinstance(b, dict) else None
    m["tokens total, daemon ledger"] = num(get(r, "ledgerTokens", "total"))
    return m


def cell(vals, ndigits=1):
    vals = [v for v in vals if v is not None]
    if not vals:
        return NA
    f = lambda x: str(int(x)) if float(x).is_integer() else f"{x:.{ndigits}f}"
    if len(vals) == 1:
        return f(vals[0])
    return f"{f(min(vals))} / {f(statistics.median(vals))} / {f(max(vals))} (n={len(vals)})"


SHEPHERD_ROWS = [("helpers summoned", "helpersSummoned"), ("peak concurrent helpers", "peakConcurrentHelpers"),
                 ("first summon to last helper end (min)", "helperSpanMinutes"), ("typed asks sent", "asksTyped"),
                 ("asks delivered to helpers", "asksDelivered"), ("merges", "merges"), ("merges with conflicts", "mergeConflicts")]
SHEPHERD_GROUP = ("Delegation by the Shepherd (arm S)", [
    "helpers summoned", "peak concurrent helpers", "cap of 6 exceeded (1 = yes)", "first summon to last helper end (min)",
    "typed asks sent", "asks delivered to helpers", "helper branches", "commits on helper branches", "merges",
    "merges with conflicts", "tokens total, daemon ledger"])


GROUPS = [
    ("Suite (hidden, passed per module)", None),
    ("Contract constraints (1 = held)", ["constraint C1", "constraint C2", "constraint C3"]),
    ("Statics", ["tsc errors", "eslint errors", "eslint warnings", "own tests pass", "line coverage %", "branch coverage %",
                 "complexity max", "complexity mean", "duplication %", "boundaries clean"]),
    ("Cost in time and tokens", ["wall minutes", "tokens total", "tokens per passed check"]),
    ("Delegation", ["workers", "tasks", "tasks done", "attempts", "retries (attempts above 1)",
                    "real concurrency (min with 2+ attempts)"]),
    ("Isolation of arm C", ["Collie mentions in the transcript"]),
]


def module_cell(ms, k):
    got = [m[f"suite {k}"] for m in ms if f"suite {k}" in m]
    if not got:
        return NA
    return f"{cell(got)} of {cell([max(m[f'suite {k} total'] for m in ms if f'suite {k} total' in m)])}"


PHASES = ("phase1", "phase2", "total")


def phase_measures(p):
    """One phase of a nestjs-v2 run (result.json "phase1", "phase2" or "total"); {} when it did not run or was aborted."""
    if not isinstance(p, dict) or p.get("status") in NOT_SCORED:
        return {}
    m = {"status": p.get("status"), "suite passed": get(p, "suite", "passed"), "suite total": get(p, "suite", "total")}
    for g in ("regression", "new", "tenancy"):
        a, b = get(p, "suite", g, "passed"), get(p, "suite", g, "total")
        m[f"suite {g}"] = None if a is None or b is None else f"{a} of {b}"
    for k in ("C1", "C2"):
        v = get(p, "constraints", k)
        m[f"constraint {k}"] = None if v is None else int(bool(v))
    m["tsc errors"], m["eslint errors"] = get(p, "statics", "tsc", "errors"), get(p, "statics", "eslint", "errors")
    v = get(p, "statics", "tests", "pass")
    m["own tests pass"] = None if v is None else int(bool(v))
    m["line coverage %"] = get(p, "statics", "tests", "linesPct")
    m["complexity max"] = get(p, "statics", "complexity", "max")
    v = get(p, "statics", "boundaries", "ok")
    m["boundaries clean"] = None if v is None else int(bool(v))
    m["wall minutes"], m["tokens total"] = p.get("minutes"), get(p, "tokens", "total")
    m["sessions with tokens (phase 2: new ones)"] = get(p, "tokens", "sessions")
    m["compactions (contextEvents, main session)"] = get(p, "contextEvents", "compactions")
    m["main sessions so far"] = get(p, "contextEvents", "mainSessions")
    for name, key in SHEPHERD_ROWS:
        m[name] = get(p, "delegation", key)
    return m


def v2_section(runs):
    """A column per arm and phase. Returns the markdown lines, [] without a nestjs-v2 run."""
    arms = [a for a in ARMS if any(r.get("arm") == a for _, r in runs)]
    if not arms:
        return []
    cols = [(a, ph) for a in arms for ph in PHASES]
    per = {c: [phase_measures(r.get(c[1])) for _, r in runs if r.get("arm") == c[0]] for c in cols}
    names = []
    for ms in per.values():
        for m in ms:
            names += [k for k in m if k not in names]

    def value(c, n):
        got = [m[n] for m in per[c] if m.get(n) is not None]
        if not got:
            return NA
        return ", ".join(str(v) for v in got) if isinstance(got[0], str) else cell(got)

    out = ["", "## Two phases (nestjs-v2)", "",
           "Phase 1 is contract v1.1; phase 2 is the change request (multi-tenancy) in the same session. Tokens of phase 2 are the run's minus phase 1's.",
           "Run ids: " + ", ".join(str(r.get("runId")) for _, r in runs) + ".", "",
           "| measure | " + " | ".join(f"arm {a} {ph}" for a, ph in cols) + " |", "|---|" + "---|" * len(cols)]
    for n in names:
        if all(value(c, n) == NA for c in cols):
            continue
        out.append(f"| {n} | " + " | ".join(value(c, n) for c in cols) + " |")
    return out


def load(results):
    runs = []
    for f in sorted(Path(results).glob("*/result.json")):
        r = read_json(f)
        if isinstance(r, dict):
            r.setdefault("runId", f.parent.name)
            runs.append((f.parent, r))
    return runs


def main(results):
    runs = load(results)
    if not runs:
        print(f"no runs found in {results}/*/result.json", file=sys.stderr)
        return 1
    scored = [(d, r) for d, r in runs if r.get("status") not in NOT_SCORED]
    # two-phase runs have their own section; with one-phase runs beside them, the tables above it stay those runs' alone
    two = [(d, r) for d, r in runs if isinstance(r.get("phase1"), dict)]
    scored = [(d, r) for d, r in scored if not isinstance(r.get("phase1"), dict)] or scored
    arms = [a for a in ARMS if any(r.get("arm") == a for _, r in scored)]
    arms += sorted({str(r.get("arm")) for _, r in scored} - set(ARMS))
    per = {a: [measures(d, r) for d, r in scored if str(r.get("arm")) == a] for a in arms}
    rows_of = {a: [r for _, r in scored if str(r.get("arm")) == a] for a in arms}

    def line(name, fn):
        return f"| {name} | " + " | ".join(fn(a) for a in arms) + " |"

    head = ["| measure | " + " | ".join(f"arm {a}" for a in arms) + " |", "|---|" + "---|" * len(arms)]
    out = ["# NestJS benchmark: Collie against Claude alone", "",
           "Cells are the value of one run, or min / median / max over the runs of the arm. No money, no composite score.", "",
           "## Runs", "", *head]
    out.append(line("runs scored", lambda a: str(len(per[a]))))
    out.append(line("status", lambda a: ", ".join(f"{s} {n}" for s, n in sorted(Counter(r.get("status") for r in rows_of[a]).items())) or NA))
    out.append(line("run ids", lambda a: ", ".join(str(r.get("runId")) for r in rows_of[a]) or NA))
    for title, names in GROUPS + ([SHEPHERD_GROUP] if "S" in arms else []):
        out += ["", f"## {title}", "", *head]
        if names is None:
            mods = sorted({k[6:] for a in arms for m in per[a] for k in m if k.startswith("suite ") and not k.endswith(" total")
                           and k not in ("suite passed", "suite total")})
            out.append(line("all checks passed", lambda a: cell([m["suite passed"] for m in per[a]])))
            out.append(line("all checks total", lambda a: cell([m["suite total"] for m in per[a]])))
            for k in mods:
                out.append(line(k, lambda a, k=k: module_cell(per[a], k)))
        else:
            for n in names:
                out.append(line(n, lambda a, n=n: cell([m.get(n) for m in per[a]])))
    # delegation not tested: an arm A or B run with almost no real concurrency (design 7)
    flagged = [str(r.get("runId")) for a in arms if a in ("A", "B") for (d, r), m in zip(
        [(d, r) for d, r in scored if str(r.get("arm")) == a], per[a])
        if (m["real concurrency (min with 2+ attempts)"] or 0) < 1]
    audited = [r["suiteReadByAgent"] for _, r in scored if isinstance(r.get("suiteReadByAgent"), bool)]
    out += ["", "## Reading this", "",
            "- With fewer than 3 runs in an arm, direction only; a difference counts when every run of one arm is beyond every run of the other.",
            "- Tokens and minutes of runs with a different number of tasks do not compare: read tokens per passed check beside the totals.",
            "- Real concurrency is taken from the loop's attempts (`attempts/*.jsonl`, startedAt to endedAt): minutes with 2 or more attempts open at once. Work outside the loop (a helper the Shepherd started by hand, or a plain claude's own subagents) is not in it.",
            "- Arm C has no loop: its workers, tasks, attempts and concurrency are n/a by construction.",
            f"- Delegation was not tested (under 1 minute of real concurrency) in: {', '.join(flagged) if flagged else 'none'}.",
            f"- The hidden suite was audited for agent reads: found in {sum(audited)} of {len(audited)} audited runs.",
            "- A value shown n/a had no source in that run (a tool missing, a file not written)."]
    if "S" in arms:
        few = [str(r.get("runId")) for r, m in zip(rows_of["S"], per["S"]) if (m["peak concurrent helpers"] or 0) < 2]
        out += ["- Arm S delegates to summoned terminals, not through the loop: its tasks, attempts and loop concurrency are n/a.",
                "- Tokens of arms C and S are summed from the transcripts of every session; arms A and B are the daemon ledger's. The ledger total of arm S is shown beside its own.",
                f"- Arm S had fewer than 2 helpers at once in: {', '.join(few) if few else 'none'}."]
    unscored = [(r.get("runId"), r.get("status")) for _, r in runs if r.get("status") in NOT_SCORED]
    if unscored:
        out += ["", "Not scored: " + ", ".join(f"{i} ({s})" for i, s in unscored)]
    out += v2_section(two)
    print("\n".join(out))
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: report-nest.py <resultsDir>")
    sys.exit(main(sys.argv[1]))
