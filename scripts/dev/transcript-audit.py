#!/usr/bin/env python3
"""Structural audit of Claude Code transcripts (counts only, never text): the shapes `check` builds its golden
fixtures from (docs/superpowers/specs/2026-12-20-check-from-transcript-design.md, section 2 and 6.7).

usage: python3 -I scripts/dev/transcript-audit.py FILE.jsonl [...]
Prints, per file and in total, counts of: lines, bad lines, max line bytes, content blocks per assistant line,
lines per message.id, stop_reason, call-started (and whether it lands before its tool_use), tool_use without a
tool_result, tool_result errors, derived-from, sessionIds, compact_boundary, isCompactSummary, isSidechain, task
notifications, background tasks, type names, and the subagent files next to it. No message, command or path text.
"""
import collections, json, os, sys


def audit(path):
    c = collections.Counter()
    types, blocks, per_id, stops = collections.Counter(), collections.Counter(), collections.Counter(), collections.Counter()
    tool_use_at, result_at, started_at, sessions = {}, {}, {}, set()
    for n, raw in enumerate(open(path, "rb")):
        c["lines"] += 1
        c["maxLineBytes"] = max(c["maxLineBytes"], len(raw))
        if not raw.endswith(b"\n"):
            c["unterminated"] += 1
        try:
            e = json.loads(raw)
        except ValueError:
            c["badLines"] += 1
            continue
        t, st = e.get("type"), e.get("subtype")
        types[t if st is None else f"{t}/{st}"] += 1
        if e.get("sessionId"):
            sessions.add(e["sessionId"])
        if e.get("isSidechain"):
            c["isSidechain"] += 1
        if t == "derived-from":
            c["derivedFrom"] += 1
        if t == "system" and st == "compact_boundary":
            c["compactBoundary"] += 1
        if e.get("isCompactSummary"):
            c["isCompactSummary"] += 1
        if t == "call-started":
            started_at[e.get("toolUseId")] = n
        if e.get("toolUseResult") and isinstance(e["toolUseResult"], dict) and e["toolUseResult"].get("backgroundTaskId"):
            c["backgroundTasks"] += 1
        msg = e.get("message") if isinstance(e.get("message"), dict) else {}
        content = msg.get("content")
        if t == "assistant":
            per_id[msg.get("id")] += 1
            stops[str(msg.get("stop_reason"))] += 1
            if isinstance(content, list):
                blocks[len(content)] += 1
                for b in content:
                    if b.get("type") == "tool_use":
                        tool_use_at[b.get("id")] = n
        if t == "user":
            if isinstance(content, str) and "<task-notification>" in content:
                c["taskNotifications"] += 1
            if isinstance(content, list):
                for b in content:
                    if b.get("type") == "tool_result":
                        result_at[b.get("tool_use_id")] = n
                        if b.get("is_error"):
                            c["toolResultErrors"] += 1
                    if b.get("type") == "text" and "<task-notification>" in (b.get("text") or ""):
                        c["taskNotifications"] += 1
    c["sessionIds"] = len(sessions)
    c["toolUses"] = len(tool_use_at)
    c["toolUseNoResult"] = sum(1 for i in tool_use_at if i not in result_at)
    c["resultBeforeUse"] = sum(1 for i, n in result_at.items() if i in tool_use_at and n < tool_use_at[i])
    c["callStarted"] = len(started_at)
    c["callStartedBeforeToolUse"] = sum(1 for i, n in started_at.items() if i in tool_use_at and n < tool_use_at[i])
    c["callStartedNoToolUse"] = sum(1 for i in started_at if i not in tool_use_at)
    ids = collections.Counter(per_id.values())
    c["messageIds"] = len(per_id)
    c["linesPerIdMax"] = max(per_id.values(), default=0)
    sub = os.path.join(os.path.splitext(path)[0], "subagents")
    c["subagentFiles"] = len([f for f in os.listdir(sub) if f.endswith(".jsonl")]) if os.path.isdir(sub) else 0
    return c, types, blocks, ids, stops


def main(paths):
    total = collections.Counter()
    for p in paths:
        c, types, blocks, ids, stops = audit(p)
        total.update(c)
        total["linesPerIdMax"] = max(total["linesPerIdMax"], c["linesPerIdMax"])
        total["maxLineBytes"] = max(total["maxLineBytes"], c["maxLineBytes"])
        print(f"{os.path.basename(p)[:8]}: {dict(c)}")
        print(f"  blocks/assistant line: {dict(sorted(blocks.items()))}; lines/message.id: {dict(sorted(ids.items()))}")
        print(f"  stop_reason: {dict(stops)}; types: {len(types)} {sorted(types)}")
    print(f"TOTAL ({len(paths)} files): {dict(total)}")


if __name__ == "__main__":
    main(sys.argv[1:])
