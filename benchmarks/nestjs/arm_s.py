#!/usr/bin/env python3
"""What arm S (a Shepherd with summoned terminals) is measured by.

arm_s.py size <runRepo> <workdir>                                        changes when any terminal of the run writes
arm_s.py collect <root> <runRepo> <workdir> <shepherdId> <refsBefore>    JSON on stdout (run.sh: arm-s.json)

Tokens are those of the transcripts, the method of arm C: every session started in the run repo or the paddock, or under
either (a helper's worktree), by the "cwd" the transcript itself records. The daemon's ledger total is reported beside it.
Helpers come from the poll's samples of workspace.json (<root>/helper-samples.txt, "epoch id name") joined with the ledger's
terminals, which also has a helper that lived between two polls. Only usage numbers, paths and tool-call inputs are read.
"""
import glob, hashlib, json, os, re, subprocess, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import transcript_usage

CAP = 6


def _encode(path):
    return re.sub(r"[^A-Za-z0-9]", "-", path)


def _rows(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            for line in f:
                try:
                    d = json.loads(line)
                except ValueError:
                    continue
                if isinstance(d, dict):
                    yield d
    except OSError:
        return


def _candidates(bases):
    """(transcript, is in the directory of a base itself): directory names under ~/.claude/projects are ambiguous
    ("b-s1-x" and "b-s1/x" encode alike), so anything else still has to prove its cwd."""
    projects = os.environ.get("CLAUDE_PROJECTS") or os.path.expanduser("~/.claude/projects")
    out = {}
    for base in bases:
        enc = _encode(os.path.realpath(base))
        for d in glob.glob(os.path.join(glob.escape(projects), enc + "*")):
            name = os.path.basename(d)
            if name != enc and not name.startswith(enc + "-"):
                continue
            for f in glob.glob(glob.escape(d) + "/**/*.jsonl", recursive=True):
                out[f] = out.get(f, False) or name == enc
    return out


def run_transcripts(bases):
    real = [os.path.realpath(b) for b in bases]
    out = []
    for f, exact in sorted(_candidates(bases).items()):
        cwd = next((r["cwd"] for r in _rows(f) if isinstance(r.get("cwd"), str)), None)
        if exact if cwd is None else any(cwd == b or cwd.startswith(b + "/") for b in real):
            out.append(f)
    return out


def size(bases):
    """Cheap (stat only): a neighbour run sharing the name prefix may count too, which only delays a stall."""
    files = _candidates(bases)
    return f"{len(files)} {sum(os.path.getsize(f) for f in files if os.path.exists(f))}"


def typed_asks(files):
    """Asks sent with an objective, from the tool calls (`collie ask ... --objective` or the collie MCP ask), refused ones out.
    The daemon's events do not say whether an ask was typed. An ask inside a shell loop counts once."""
    calls, failed = {}, set()
    for f in files:
        for r in _rows(f):
            content = (r.get("message") or {}).get("content")
            for c in content if isinstance(content, list) else []:
                if not isinstance(c, dict):
                    continue
                if c.get("type") == "tool_result" and c.get("is_error"):
                    failed.add(c.get("tool_use_id"))
                elif c.get("type") == "tool_use":
                    inp = c.get("input") or {}
                    if c.get("name") == "Bash":
                        n = sum("--objective" in part for part in re.split(r"\bcollie\s+ask\b", str(inp.get("command", "")))[1:])
                    else:
                        n = int(c.get("name") == "mcp__collie__ask" and bool(inp.get("objective")))
                    calls[c.get("id")] = n
    return sum(n for i, n in calls.items() if i not in failed)


def _key(terminal_id):
    return hashlib.sha256(terminal_id.encode()).hexdigest()[:8]   # the ledger's terminal key (TokenLedger.terminalKey)


def helpers(samples, turns, shep):
    """samples: [(epoch, terminalId)]; turns: ledger lines. Peak is what one poll saw, so a helper that came and went
    between two polls is in the count and not in the peak."""
    samples = [(t, i) for t, i in samples if i != shep]
    per_tick = {}
    for t, i in samples:
        per_tick.setdefault(t, set()).add(i)
    mine = [t for t in turns if t.get("terminal") and t.get("terminal") != _key(shep)]
    keys = {_key(i) for _, i in samples} | {t["terminal"] for t in mine}
    peak = max((len(s) for s in per_tick.values()), default=0)
    ends = [t["at"] for t in mine if isinstance(t.get("at"), (int, float))] or [t for t, _ in samples]
    span = round((max(ends) - min(per_tick)) / 60, 1) if per_tick else None
    return {"helpersSummoned": len(keys), "peakConcurrentHelpers": peak, "helperCapExceeded": peak > CAP,
            "helperSpanMinutes": span}


def git_facts(workdir, before, own):
    """Commits made on each new branch (its reflog) and the merges that conflict when replayed. Integration done by
    rebase or cherry-pick leaves no merge and is not counted."""
    def git(*a):
        return subprocess.run(["git", "-C", workdir, *a], capture_output=True, text=True)

    heads = git("for-each-ref", "--format=%(refname)", "refs/heads")
    if heads.returncode != 0:
        return {"helperBranchCommits": None, "merges": None, "mergeConflicts": None}
    branches = {}
    for ref in heads.stdout.split():
        name = ref[len("refs/heads/"):]
        if ref in before or name in own:
            continue
        log = git("log", "-g", "--format=%gs", ref, "--").stdout.splitlines()
        branches[name] = sum(1 for s in log if s.startswith(("commit:", "commit (initial):")))
    log = git("log", "--all", "--merges", "--format=%P", *(["--not", *before] if before else []))
    parents = [l.split() for l in log.stdout.splitlines() if l]
    codes = [git("merge-tree", "--write-tree", p[0], p[1]).returncode for p in parents if len(p) == 2]
    return {"helperBranchCommits": branches, "merges": len(parents),
            "mergeConflicts": codes.count(1) if all(c in (0, 1) for c in codes) else None}


def collect(root, repo, workdir, shep, before, own=(), since=0):
    files = run_transcripts([repo, workdir])
    turns = [t for f in sorted(glob.glob(glob.escape(root) + "/metrics/tokens.jsonl*")) for t in _rows(f)]
    samples = []
    try:
        with open(f"{root}/helper-samples.txt", encoding="utf-8") as f:
            for line in f:
                p = line.split()
                if len(p) >= 2 and p[0].isdigit():
                    samples.append((int(p[0]), p[1]))
    except OSError:
        pass
    # a phase's helper counts (nestjs-v2); the ledger total below stays the run's
    mine = [t for t in turns if not since or (t.get("at") or 0) >= since]
    samples = [s for s in samples if s[0] >= since]
    delivered = sum(1 for f in glob.glob(glob.escape(root) + "/metrics/memory-*.jsonl") for e in _rows(f)
                    if e.get("type") == "askDelivered" and e.get("terminal") != shep)
    ledger = {"total": sum(t.get(k, 0) for t in turns for k in ("input", "output", "cacheRead", "cacheWrite")),
              "sessions": len({t.get("session") for t in turns})} if turns else None
    return {"tokens": transcript_usage.usage(files), "ledgerTokens": ledger,
            "delegation": {**helpers(samples, mine, shep), "asksTyped": typed_asks(files), "asksDelivered": delivered,
                           **git_facts(workdir, before, own)},
            "transcriptPaths": files}


if __name__ == "__main__":
    a = sys.argv[1:]
    if len(a) == 3 and a[0] == "size":
        print(size(a[1:]))
    elif len(a) == 6 and a[0] == "collect":
        root, repo, workdir, shep, refs = a[1:]
        with open(refs, encoding="utf-8") as f:
            before = f.read().split()
        run = os.path.basename(repo)
        print(json.dumps(collect(root, repo, workdir, shep, before, own={f"run-{run}", f"collie/b-{run}"}), indent=2))
    else:
        sys.exit("usage: arm_s.py size <runRepo> <workdir> | collect <root> <runRepo> <workdir> <shepherdId> <refsBefore>")
