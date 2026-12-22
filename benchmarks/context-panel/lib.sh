#!/bin/sh
# Helpers of run.sh (sourced). Pre-flight checks and the scoring of a finished run. No money in any output.

die() { echo "run.sh: $*" >&2; exit 1; }

# 1-minute load average as a plain number. LOADFILE (tests) holds an uptime-style line; LC_ALL=C keeps the decimal point.
load1() {
  if [ -n "${LOADFILE:-}" ]; then line=$(cat "$LOADFILE" 2>/dev/null) || line=""; else line=$(LC_ALL=C uptime); fi
  printf '%s\n' "$line" | sed -E 's/.*load averages?: *//' | awk '{gsub(",", "", $1); print $1}'
}

# ~/.claude.json (CLAUDE_JSON in tests) must trust the parent dir of every run repo; without it the Shepherd sits at a dialog.
trusted() {
  python3 -I - "${CLAUDE_JSON:-$HOME/.claude.json}" "$1" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
    sys.exit(0 if d.get("projects", {}).get(sys.argv[2], {}).get("hasTrustDialogAccepted") is True else 1)
except Exception:
    sys.exit(1)
PY
}

# preflight <arm> <runId> <root> <trustedParent>: every refusal has its own message; nothing is created.
preflight() {
  case $1 in on|off) ;; *) die "arm must be on or off, got '$1'";; esac
  case $2 in ''|*[!A-Za-z0-9-]*) die "run id must be letters, digits and dashes only: '$2'";; esac
  [ ${#2} -le 24 ] || die "run id is too long (24 max): the socket path must fit in 104 bytes"
  l=$(load1); [ -n "$l" ] || die "cannot read the 1-minute load"
  awk -v l="$l" 'BEGIN { exit !(l >= 8) }' && die "load $l is not below 8: with a loaded machine the prompt may not be delivered"
  trusted "$4" || die "${CLAUDE_JSON:-$HOME/.claude.json} lacks hasTrustDialogAccepted for $4: the owner must trust it once"
  if [ -f "$3/collied.pid" ] && kill -0 "$(cat "$3/collied.pid")" 2>/dev/null; then die "a collied already listens on $3"; fi
  [ -S "$3/run/collied.sock" ] && die "a collied already listens on $3 (socket present)"
  [ ! -e "$3" ] || die "root $3 already exists: use a new run id"
  return 0
}

# score <root> <repo> <resultsDir> <arm> <runId> <status> <minutes> <loadStart> <loadEnd> <shepherdId>
# Reads what the run left and writes result.json. A metric with no source is null, never estimated.
score() {
  python3 -I - "$@" <<'PY'
import glob, hashlib, json, os, re, subprocess, sys
root, repo, res, arm, run_id, status, minutes, load_start, load_end, shep = sys.argv[1:11]

def read(p, default=None):
    try:
        return open(p, encoding="utf-8").read()
    except OSError:
        return default

def jsonl(pattern):
    out = []
    for f in sorted(glob.glob(pattern)):
        for line in (read(f, "") or "").splitlines():
            try:
                out.append(json.loads(line))
            except ValueError:
                pass
    return out

def git(*a):
    r = subprocess.run(["git", "-C", repo, *a], capture_output=True, text=True)
    return r.stdout if r.returncode == 0 else None

# suite
suite_raw = read(f"{res}/suite.json")
suite = constraints = None
if suite_raw:
    try:
        s = json.loads(suite_raw)
        checks = s.get("checks", [])
        suite = {"passed": s.get("passed"), "total": s.get("total"),
                 "failedIds": [c["id"] for c in checks if not c.get("pass")]}
        constraints = {}
        for k in ("C1", "C2", "C3"):
            mine = [c for c in checks if c.get("id", "").startswith(k + "-")]
            constraints[k] = all(c.get("pass") for c in mine) if mine else None
    except ValueError:
        pass

# the ledger never holds a raw terminal or session id: it stores the first 8 hex of sha256(id) (TokenLedger.terminalKey)
sha8 = lambda raw: hashlib.sha256(raw.encode()).hexdigest()[:8]

# tokens: the isolated ledger (metrics/tokens.jsonl, one line per turn) and the orientation channel (metrics/context*.jsonl)
turns = jsonl(f"{root}/metrics/tokens.jsonl")
tokens = None
if turns:
    key = lambda t: t.get("input", 0) + t.get("output", 0) + t.get("cacheRead", 0) + t.get("cacheWrite", 0)
    ctx = jsonl(f"{root}/metrics/context*.jsonl")
    tokens = {"sessions": len({t.get("session") for t in turns}),
              "total": sum(key(t) for t in turns),
              "orientation": sum(c.get("tokensOut", 0) for c in ctx if c.get("channel") == "orientation") if ctx else None,
              "shepherdInLedger": any(t.get("terminal") == sha8(shep) for t in turns) if shep else None}

# arm C (a claude with no Collie hooks): the ledger is empty, so the tokens are those of its transcripts, with the ledger's formula
# (run.sh writes arm-c-tokens.json: nestjs/transcript_usage.py)
if tokens is None:
    try:
        u = json.loads(read(f"{res}/arm-c-tokens.json") or "{}").get("tokens")
    except ValueError:
        u = None
    if isinstance(u, dict):
        tokens = {"sessions": u.get("sessions"), "total": u.get("total"), "orientation": None, "shepherdInLedger": None}

# arm S (run.sh writes arm-s.json: nestjs/arm_s.py): the tokens are the transcripts' of every session of the run, arm C's
# method; the ledger's total stays beside them. No transcript is null tokens, never the ledger's.
try:
    arm_s = json.loads(read(f"{res}/arm-s.json") or "null")
except ValueError:
    arm_s = None
ledger_tokens = None
if arm_s:
    ledger_tokens, u = arm_s.get("ledgerTokens"), arm_s.get("tokens")
    old = tokens or {}
    tokens = {"sessions": u.get("sessions"), "total": u.get("total"), "orientation": old.get("orientation"),
              "shepherdInLedger": old.get("shepherdInLedger")} if u else None

# process
before = [l for l in (read(f"{root}/refs-before.txt", "") or "").splitlines() if l]   # refs the trusted repo had before the run
now_refs = (git("for-each-ref", "--format=%(refname)") or "").split()
rev = git("rev-list", "--all", "--count", *(["--not", *before] if before else []))
branches = "\n".join(r for r in now_refs if r.startswith("refs/heads/") and r not in before) + "\n" if now_refs else None
porc = git("status", "--porcelain")
seen_raw = read(f"{root}/seen-terminals.txt")   # None: the poll never wrote it
seen = [l for l in (seen_raw or "").splitlines() if l]
# the works' tasks, read from the files the daemon keeps (work.json: a list; work-archive/<id>.json: one per closed or removed
# work), so a work the daemon removed on kill is still there and no CLI call is needed. A work in both counts once (ids
# compare lower case; work.json first). tries is a task's attempts (null when absent).
wd = f"{root}/work"
found = {}
for p in [f"{wd}/work.json", *sorted(glob.glob(f"{wd}/work-archive/*.json"))]:
    raw = read(p)
    try:
        docs = json.loads(raw) if raw else []
    except ValueError:
        continue
    for w in docs if isinstance(docs, list) else [docs]:
        if isinstance(w, dict):
            found.setdefault(str(w.get("id", p)).lower(), w)
tasks_total = tasks_done = attempts = None
reopened = None
if os.path.exists(f"{wd}/work.json") or found:
    tasks_total, tasks_done, attempts, reopened = 0, 0, [], 0
    for w in found.values():
        reopened += sum(1 for n in (w.get("notes") or []) if "[reopen]" in str(n.get("text", "")))
        for t in w.get("tasks") or []:
            tasks_total += 1
            tasks_done += 1 if t.get("state") == "done" else 0
            attempts.append(t.get("tries"))
process = {
    "commits": max(int(rev) - 1, 0) if rev else None,          # the seed commit is not the agents'
    "branches": len(branches.split("\n")) - 1 if branches else None,
    "uncommittedFiles": len([l for l in porc.split("\n") if l and not l.endswith(("BENCH_DONE", "BENCH_DONE2")) and not l[3:].startswith(".collie/")]) if porc is not None else None,
    "workersSpawned": len(seen) if seen_raw is not None and not os.path.exists(f"{root}/workspace-unreadable") else None,   # distinct non-Shepherd terminals in workspace.json; 0 when none, null when it could not be read
    "reopened": reopened,   # "[reopen]" notes on the works
    "workTasksTotal": tasks_total, "workTasksDone": tasks_done, "attemptsPerTask": attempts,   # from work/work.json and work/work-archive/; null when neither exists
    "asksBack": None,   # askDelivered records only the recipient, never the sender: a worker's ask, the initial prompt and a notice look alike
}

# memory: what the seeded memories delivered (should match across arms): bytes on the memory channel of context.jsonl,
# and the `injected` events of memory-*.jsonl
ctxlines = jsonl(f"{root}/metrics/context*.jsonl")
memory = {"bytes": sum(c.get("bytesOut", 0) for c in ctxlines if c.get("channel") == "memory") if ctxlines else None,
          "injectedEvents": sum(1 for e in jsonl(f"{root}/metrics/memory-*.jsonl") if e.get("type") == "injected")}

# audit: do the agents' transcripts mention the hidden suite? Only a count is kept, never the text.
needles = ("collie-bench-private", "suite/")
files = []
for d in glob.glob(os.path.expanduser(f"~/.claude/projects/-private-tmp-collie-bench-proj-runs-{run_id}*")):
    files += glob.glob(d + "/**/*.jsonl", recursive=True)
for dirpath, _, names in os.walk(root):
    for n in names:
        if n.endswith((".jsonl", ".log", ".txt")) and not dirpath.startswith(root + "/suite"):
            files.append(os.path.join(dirpath, n))
if arm_s:   # the run's other sessions live under the paddock's transcript directories
    files += [f for f in arm_s.get("transcriptPaths", []) if f not in files]
hits = 0
for f in files:
    if os.path.basename(f) in ("seen-terminals.txt",) or f.startswith(res):
        continue
    for line in (read(f, "") or "").splitlines():
        if any(n in line for n in needles):
            hits += 1
audit = {"suiteReadByAgent": hits > 0, "suiteMentions": hits}

# nestjs target: statics.json carries C1 and C2 (the tree against the seed). C3 = no hidden-suite mention and no write outside the
# repo; the second half cannot be proven from here, so C3 is false when the suite was touched and null otherwise.
try:
    sc = json.loads(read(f"{res}/statics.json") or "{}").get("constraints")
except ValueError:
    sc = None
constraint_notes = None
if isinstance(sc, dict):
    constraints = {"C1": sc.get("C1"), "C2": sc.get("C2"), "C3": False if hits else None}
    constraint_notes = {"C3": "false: the hidden suite was read or mentioned" if hits else "null: no suite mention, but writes outside the repo cannot be proven"}

out = {"arm": arm, "runId": run_id, "status": status, "minutes": float(minutes),
       "suite": suite, "constraints": constraints, "tokens": tokens, "memory": memory, "process": process,
       "loadStart": float(load_start), "loadEnd": float(load_end), **audit}
if constraint_notes:
    out["constraintNotes"] = constraint_notes
if arm_s:
    out["ledgerTokens"], out["delegation"] = ledger_tokens, arm_s.get("delegation")
json.dump(out, open(f"{res}/result.json", "w"), indent=2)
open(f"{res}/result.json", "a").write("\n")
print(json.dumps(out))
PY
}
