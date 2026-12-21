#!/usr/bin/env python3
"""Writes terminals.json, works.json and tokens.json. Same seed, same bytes. Invented data only."""
import argparse, json, os, random
from datetime import datetime, timedelta, timezone

ANCHOR = datetime(2026, 9, 22, tzinfo=timezone.utc)  # first day of the token series
DAYS = 90
END = ANCHOR + timedelta(days=DAYS) - timedelta(seconds=1)
ADJ = ["amber", "brisk", "calm", "dusty", "eager", "fuzzy", "gentle", "hazy", "ivory", "jolly",
       "keen", "lunar", "mellow", "nimble", "olive", "plucky", "quiet", "rusty", "sunny", "tidy"]
NOUN = ["otter", "heron", "badger", "falcon", "gecko", "lynx", "marmot", "newt", "osprey", "panda",
        "quail", "raven", "stoat", "tapir", "urchin", "vole", "wombat", "yak", "zebu", "ibex"]
PRESETS = ["claude", "codex", "shell"]
DIRS = ["/srv/demo/alpha", "/srv/demo/bravo", "/srv/demo/charlie", "/srv/demo/delta", "/srv/demo/echo"]
VERBS = ["Draft", "Review", "Wire up", "Polish", "Split", "Document", "Measure", "Sketch", "Verify", "Tidy"]
THINGS = ["the intake form", "the nightly digest", "the sync worker", "the usage report", "the invite flow",
          "the audit trail", "the search box", "the import step", "the retry policy", "the status badge"]
T_STATUS = ["running", "idle", "stopped", "failed"]
W_STATE = ["planned", "active", "done", "blocked"]


def ts(dt):
    return dt.strftime("%Y-%m-%dT%H:%M:%SZ")


def stamp(r, lo, hi):
    return lo + timedelta(seconds=r.randrange(int((hi - lo).total_seconds())))


def terminals(r):
    out = []
    for i in range(1, 61):
        created = stamp(r, ANCHOR, END - timedelta(days=1))
        updated = stamp(r, created, END)
        out.append({
            "id": f"t-{i:03d}",
            "name": f"{r.choice(ADJ)}-{r.choice(NOUN)}-{i}",
            "status": T_STATUS[i % 4] if i <= 20 else r.choice(T_STATUS),
            "preset": r.choice(PRESETS),
            "cwd": r.choice(DIRS),
            "tokens": r.randrange(1, 60) * 1000,
            "createdAt": ts(created),
            "updatedAt": ts(updated),
        })
    # awkward names for CSV quoting and non-ASCII sorting
    out[6]["name"] = "Build, staging"
    out[18]["name"] = 'The "night" shift'
    out[32]["name"] = "café-runner"
    out[44]["name"] = "line one\nline two"
    # equal sort keys, to exercise tie-breaking by id (t-010, t-011, t-012 share tokens; t-010, t-011 share createdAt)
    out[10]["createdAt"] = out[9]["createdAt"]
    out[10]["updatedAt"] = out[9]["updatedAt"] = max(out[9]["updatedAt"], out[9]["createdAt"])
    out[11]["tokens"] = out[10]["tokens"] = out[9]["tokens"]
    return out


def works(r, terms):
    out = []
    for i in range(1, 26):
        created = stamp(r, ANCHOR, END - timedelta(days=2))
        tasks = []
        for j in range(1, r.randrange(2, 7)):
            tasks.append({
                "id": f"w-{i:03d}-k{j}",
                "title": f"{r.choice(VERBS)} {r.choice(THINGS)}",
                "state": r.choice(["todo", "doing", "done"]),
                "terminalId": r.choice(terms)["id"] if r.random() < 0.7 else None,
                "updatedAt": ts(stamp(r, created, END)),
            })
        out.append({
            "id": f"w-{i:03d}",
            "title": f"{r.choice(VERBS)} {r.choice(THINGS)}",
            "state": W_STATE[i % 4] if i <= 8 else r.choice(W_STATE),
            "createdAt": ts(created),
            "updatedAt": ts(stamp(r, created, END)),
            "tasks": tasks,
        })
    assert {t["state"] for w in out for t in w["tasks"]} == {"todo", "doing", "done"}
    return out


def tokens(r):
    out = []
    for d in range(DAYS):
        i, o = r.randrange(2000, 40000), r.randrange(500, 12000)
        out.append({"date": ts(ANCHOR + timedelta(days=d)), "input": i, "output": o, "total": i + o})
    return out


OFFSETS = [180, -300, 330, -480, 540, 60, -120]  # minutes east of UTC


def skew(rows, r):
    """About 15% of createdAt/updatedAt values (task updatedAt too) become the same instant with a UTC offset.
    Own generator, so the base data stays what it was. tokens.json is left alone."""
    for row in rows:
        for holder in [row] + row.get("tasks", []):
            for key in ("createdAt", "updatedAt"):
                if key in holder and r.random() < 0.15:
                    off = r.choice(OFFSETS)
                    dt = datetime.strptime(holder[key], "%Y-%m-%dT%H:%M:%SZ") + timedelta(minutes=off)
                    sign = "+" if off >= 0 else "-"
                    holder[key] = f"{dt.strftime('%Y-%m-%dT%H:%M:%S')}{sign}{abs(off) // 60:02d}:{abs(off) % 60:02d}"


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--seed", type=int, default=7)
    p.add_argument("--out", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures"))
    a = p.parse_args()
    r = random.Random(a.seed)
    t = terminals(r)
    data = {"terminals": t, "works": works(r, t), "tokens": tokens(r)}
    sk = random.Random(f"skew-{a.seed}")
    skew(data["terminals"], sk)
    skew(data["works"], sk)
    os.makedirs(a.out, exist_ok=True)
    for name, obj in data.items():
        with open(os.path.join(a.out, f"{name}.json"), "w", encoding="utf-8", newline="\n") as f:
            json.dump(obj, f, indent=2, ensure_ascii=False)
            f.write("\n")


if __name__ == "__main__":
    main()
