#!/usr/bin/env python3
"""The per-phase measures of run.sh --target nestjs-v2.

phase.py measure <N> <resDir> <root> <runRepo> <workdir> <shepherdId> <C|S> <refsBefore> <status> <minutes> <since>
    reads <resDir>/p<N>-suite.json and p<N>-statics.json, writes <resDir>/phase<N>.json. Tokens and compactions are
    cumulative there; `merge` subtracts. <since> (epoch) limits arm S's helper counts to the phase.
phase.py delivered <runRepo> <workdir> <messageFile>   exit 0 when the message's first line is in a user record
phase.py merge <resDir>     adds phase1, phase2 and total to result.json

Only record types, ids, usage numbers and, for `delivered`, the harness's own first line are read, never other content.
"""
import json, os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import arm_s
import transcript_usage

GROUPS = ("regression", "new", "tenancy")
TOKEN_KEYS = ("sessions", "turns", "total", "input", "output", "cacheRead", "cacheWrite")


def read_json(p):
    try:
        with open(p, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def suite(path):
    s = read_json(path)
    if not isinstance(s, dict) or not isinstance(s.get("checks"), list):
        return None
    out = {"passed": s.get("passed"), "total": s.get("total"),
           "failedIds": [c.get("id") for c in s["checks"] if not c.get("pass")]}
    for g in GROUPS:
        mine = [c for c in s["checks"] if c.get("tag") == g]
        out[g] = {"passed": sum(1 for c in mine if c.get("pass")), "total": len(mine)} if mine else None
    return out


def main_transcripts(files, root, shep, arm):
    """The main session's transcripts. C: every one that is not a subagent's. S: those whose session the daemon's ledger
    books to the Shepherd (its helpers may start in the same folder). None when that cannot be told."""
    own = [f for f in files if "/subagents/" not in f]
    if arm != "S":
        return own
    mine = {t.get("session") for t in arm_s._rows(f"{root}/metrics/tokens.jsonl") if t.get("terminal") == arm_s._key(shep)}
    out = [f for f in own if any(arm_s._key(str(r["sessionId"])) in mine for r in arm_s._rows(f) if r.get("sessionId"))]
    return out or None


def context_events(files):
    if files is None:
        return None
    sessions, marks = set(), set()
    for f in files:
        for r in arm_s._rows(f):
            if r.get("sessionId"):
                sessions.add(r["sessionId"])
            if r.get("type") == "system" and r.get("subtype") == "compact_boundary":
                marks.add(r.get("uuid") or (f, r.get("timestamp")))
    return {"compactions": len(marks), "mainSessions": len(sessions)}


def measure(n, res, root, repo, workdir, shep, arm, refs, status, minutes, since):
    files = arm_s.run_transcripts([repo, workdir])
    statics = read_json(f"{res}/p{n}-statics.json")
    out = {"status": status, "minutes": float(minutes), "suite": suite(f"{res}/p{n}-suite.json"), "statics": statics,
           "constraints": (statics or {}).get("constraints"), "tokens": transcript_usage.usage(files),
           "contextEvents": context_events(main_transcripts(files, root, shep, arm))}
    if arm == "S":
        try:
            with open(refs, encoding="utf-8") as f:
                before = f.read().split()
        except OSError:
            before = []
        run = os.path.basename(repo)
        c = arm_s.collect(root, repo, workdir, shep, before, own={f"run-{run}", f"collie/b-{run}"}, since=float(since))
        out["delegation"] = c["delegation"]
    with open(f"{res}/phase{n}.json", "w", encoding="utf-8") as f:
        json.dump(out, f, indent=2)


def delivered(repo, workdir, message):
    with open(message, encoding="utf-8") as f:
        first = f.readline().strip()
    for f in arm_s.run_transcripts([repo, workdir]):
        if "/subagents/" in f:
            continue
        for r in arm_s._rows(f):
            content = (r.get("message") or {}).get("content") if r.get("type") == "user" else None
            if content is not None and first in json.dumps(content, ensure_ascii=False):
                return True
    return False


def minus(b, a, keys):
    """b - a, key by key; None stays None (a number with no source is never 0)."""
    if not isinstance(b, dict) or not isinstance(a, dict):
        return None
    return {k: (b[k] - a[k] if isinstance(b.get(k), int) and isinstance(a.get(k), int) else None) for k in keys}


def phase2_of(p1, p2):
    """phase2.json is cumulative: take phase 1 out of it. "sessions" is then the sessions phase 2 added."""
    q = dict(p2)
    q["tokens"] = minus(p2["tokens"], p1["tokens"], TOKEN_KEYS)
    ev = minus(p2["contextEvents"], p1["contextEvents"], ("compactions",))
    q["contextEvents"] = ev and {**ev, "mainSessions": p2["contextEvents"]["mainSessions"]}
    if isinstance(q.get("delegation"), dict) and isinstance(p1.get("delegation"), dict):
        d = q["delegation"] = dict(q["delegation"])
        for k in ("asksTyped", "asksDelivered", "merges", "mergeConflicts"):
            a, b = p1["delegation"].get(k), d.get(k)
            d[k] = b - a if isinstance(a, int) and isinstance(b, int) else None
    return q


def merge(res):
    r = read_json(f"{res}/result.json")
    p1, p2 = read_json(f"{res}/phase1.json"), read_json(f"{res}/phase2.json")
    if r is None or p1 is None:
        sys.exit("phase.py merge: result.json or phase1.json missing")
    last = p2 or p1
    total = {"status": last["status"], "minutes": round(p1["minutes"] + (p2["minutes"] if p2 else 0), 1),
             "suite": last["suite"], "statics": last["statics"], "constraints": last["constraints"],
             "tokens": last["tokens"], "contextEvents": last["contextEvents"]}
    if os.path.exists(f"{res}/suites-skipped"):
        r["suitesSkipped"] = True
    if "delegation" in last:
        total["delegation"] = r.get("delegation")   # the final collect's, over the whole run
    r.update(target="nestjs-v2", phase1=p1, phase2=phase2_of(p1, p2) if p2 else None, total=total, minutes=total["minutes"])
    if total["tokens"]:
        r["tokens"] = {**(r.get("tokens") or {}), "sessions": total["tokens"]["sessions"], "total": total["tokens"]["total"]}
    if p2 and isinstance((r.get("process") or {}).get("commits"), int):
        r["process"]["commits"] = max(r["process"]["commits"] - 1, 0)   # "contract v2" is the harness's
    with open(f"{res}/result.json", "w", encoding="utf-8") as f:
        json.dump(r, f, indent=2)
        f.write("\n")


if __name__ == "__main__":
    a = sys.argv[1:]
    if len(a) == 12 and a[0] == "measure":
        measure(*a[1:])
    elif len(a) == 4 and a[0] == "delivered":
        sys.exit(0 if delivered(*a[1:]) else 1)
    elif len(a) == 2 and a[0] == "merge":
        merge(a[1])
    else:
        sys.exit(__doc__)
