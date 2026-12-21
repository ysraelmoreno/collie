#!/usr/bin/env python3
"""Token usage of a plain claude, from its own transcripts: transcript_usage.py <repoPath> prints JSON on stdout.

The daemon's ledger cannot see a claude that runs without Collie's hooks (arm C). Claude keeps one transcript per session under
~/.claude/projects/<repo path, every non-alphanumeric character as "-">/ (subagents in <session>/subagents/). Each assistant
message carries usage; one API message is written once per content block, so a message id counts once. The numbers are the ledger's
(lib.sh score): total = input + output + cacheRead + cacheWrite, per turn; sessions = distinct sessions. Only usage numbers are read
here, never message content. CLAUDE_PROJECTS (tests) replaces ~/.claude/projects. The repo path is resolved (/tmp is /private/tmp).
"""
import glob, json, os, re, sys


def transcripts(repo):
    root = os.environ.get("CLAUDE_PROJECTS") or os.path.expanduser("~/.claude/projects")
    d = os.path.join(root, re.sub(r"[^A-Za-z0-9]", "-", os.path.realpath(repo)))
    return sorted(glob.glob(d + "/**/*.jsonl", recursive=True))


def usage(files):
    """None when no file holds a usage line (no turn is not 0 tokens)."""
    turns, sessions = {}, set()
    for f in files:
        for line in open(f, encoding="utf-8", errors="replace"):
            if '"usage"' not in line:
                continue
            try:
                d = json.loads(line)
                m, u = d["message"], d["message"]["usage"]
                key = m.get("id") or (f, line)
                turns[key] = (u.get("input_tokens", 0), u.get("output_tokens", 0),
                              u.get("cache_read_input_tokens", 0), u.get("cache_creation_input_tokens", 0))
                sessions.add(d.get("sessionId") or f)
            except (ValueError, KeyError, TypeError, AttributeError):
                pass
    if not turns:
        return None
    i, o, r, w = (sum(t[k] for t in turns.values()) for k in range(4))
    return {"sessions": len(sessions), "turns": len(turns), "total": i + o + r + w,
            "input": i, "output": o, "cacheRead": r, "cacheWrite": w}


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: transcript_usage.py <repoPath>")
    files = transcripts(sys.argv[1])
    print(json.dumps({"transcriptFiles": len(files), "tokens": usage(files)}))
