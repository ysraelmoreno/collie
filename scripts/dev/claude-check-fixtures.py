#!/usr/bin/env python3
"""Synthetic Claude transcripts (lorem text) in the shapes the structural audit measured: one content block per line,
a message id repeated on its block lines, call-started before or after its tool_use, tool results in user lines with a
top-level toolUseResult, bookkeeping types, derived-from, compact_boundary + isCompactSummary, task notifications,
queue operations, an Esc interruption."""
import json, os, sys

out = sys.argv[1]
os.makedirs(out, exist_ok=True)
S = "5e0c9a7e-0000-4000-8000-000000000001"
n = [0]


def uid():
    n[0] += 1
    return f"00000000-0000-4000-8000-{n[0]:012d}"


def ts(sec):
    return f"2026-12-20T10:{sec // 60:02d}:{sec % 60:02d}.{(sec * 37) % 1000:03d}Z"


def base(t, sec, **kw):
    d = {"parentUuid": None, "isSidechain": False, "userType": "external", "cwd": "/tmp/repo", "sessionId": S,
         "version": "2.1.0", "gitBranch": "main", "type": t, "uuid": uid(), "timestamp": ts(sec)}
    d.update(kw)
    return d


def user(text, sec, **kw):
    return base("user", sec, message={"role": "user", "content": text}, origin={"kind": "human"}, promptId=uid(), **kw)


def block(mid, b, sec, stop=None):
    return base("assistant", sec, requestId="req_" + mid, message={
        "id": mid, "type": "message", "role": "assistant", "model": "claude-x", "content": [b], "stop_reason": stop,
        "usage": {"input_tokens": 3, "output_tokens": 9}})


def text(mid, t, sec, stop=None):
    return block(mid, {"type": "text", "text": t}, sec, stop)


def thinking(mid, sec):
    return block(mid, {"type": "thinking", "thinking": "lorem ipsum cogitat", "signature": "sig"}, sec)


def tool(mid, tid, name, inp, sec):
    return block(mid, {"type": "tool_use", "id": tid, "name": name, "input": inp, "caller": {"type": "direct"}}, sec, "tool_use")


def result(tid, content, sec, error=False):
    b = {"tool_use_id": tid, "type": "tool_result", "content": content}
    if error:
        b["is_error"] = True
    return base("user", sec, message={"role": "user", "content": [b]}, toolUseResult={"stdout": content, "stderr": "", "interrupted": False})


def started(tid, name, sec):
    return {"type": "call-started", "name": name, "toolUseId": tid, "input": {}, "lastRowUuid": uid(), "promptUuid": uid(),
            "sessionId": S, "timestamp": ts(sec)}


NOISE = [
    {"type": "api-request", "id": "r1", "params": {"x": 1}, "sessionId": S, "timestamp": ts(0)},
    {"type": "api-request-blob", "hash": "h", "message": {"role": "user", "content": [{"type": "text", "text": "lorem blob"}]}, "sessionId": S},
    {"type": "file-history-snapshot", "messageId": "m", "snapshot": {}, "isSnapshotUpdate": False},
    {"type": "data-flow-records", "records": [], "sessionId": S, "v": 1},
    {"type": "attachment", "attachment": {"type": "x"}, "sessionId": S, "uuid": "a1"},
    {"type": "ai-title", "aiTitle": "Lorem", "sessionId": S},
    {"type": "some-future-type", "text": "never shown", "sessionId": S},
]


def write(name, lines, tail=""):
    with open(os.path.join(out, name), "w", encoding="utf-8") as f:
        for l in lines:
            f.write(l if isinstance(l, str) else json.dumps(l, ensure_ascii=False, separators=(",", ":")))
            f.write("\n")
        f.write(tail)


# one turn: a prompt, a message of 3 block lines (thinking, text, tool_use), call-started before its tool_use, the
# result, a 2-block final message, bookkeeping around
write("multi-block.jsonl", NOISE[:4] + [
    user("Lorem ipsum dolor sit amet?", 1),
    {"type": "queue-operation", "operation": "enqueue", "content": "x", "sessionId": S, "timestamp": ts(1)},
    {"type": "queue-operation", "operation": "dequeue", "sessionId": S, "timestamp": ts(1)},
    started("toolu_01", "Bash", 3),
    thinking("msg_01", 2),
    text("msg_01", "Consectetur adipiscing elit.\nSed do eiusmod tempor.", 2),
    tool("msg_01", "toolu_01", "Bash", {"command": "ls -la /tmp/lorem && echo done", "description": "List lorem"}, 3),
    result("toolu_01", "total 0\nlorem\nipsum", 4),
    thinking("msg_02", 5),
    text("msg_02", "Ut enim ad minim veniam.", 6, "end_turn"),
    base("system", 6, subtype="stop_hook_summary", hookCount=1),
    base("system", 6, subtype="turn_duration", durationMs=5000, isMeta=False),
] + NOISE[4:])

# a failing tool, an MCP tool, an Agent, and a tool still in flight (call-started after its tool_use)
write("tools.jsonl", [
    user("Quis nostrud exercitation?", 10),
    tool("msg_10", "toolu_10", "Read", {"file_path": "/tmp/repo/lorem.txt"}, 11),
    result("toolu_10", "File does not exist.", 12, error=True),
    tool("msg_11", "toolu_11", "mcp__collie__ask_result", {"id": "x"}, 13),
    result("toolu_11", [{"type": "text", "text": "ok"}], 14),
    tool("msg_12", "toolu_12", "Agent", {"description": "Lorem sub-agent", "prompt": "do lorem things"}, 15),
    result("toolu_12", [{"type": "text", "text": "agent done"}], 30),
    text("msg_13", "Duis aute irure dolor.", 31),
    tool("msg_13", "toolu_13", "Bash", {"command": "swift build\n  --product lorem", "run_in_background": False}, 32),
    started("toolu_13", "Bash", 33),
])

# a resumed file (derived-from), a compaction, its summary (hidden), a task notification, an Esc interruption
write("lifecycle.jsonl", [
    {"type": "derived-from", "sessions": ["11111111-0000-4000-8000-000000000000"], "sessionId": S, "v": 1},
    user("Excepteur sint occaecat?", 40),
    text("msg_20", "Cupidatat non proident.", 41, "end_turn"),
    base("system", 42, subtype="compact_boundary", content="Conversation compacted", compactMetadata={"trigger": "auto", "preTokens": 9}, isMeta=False, level="info"),
    base("user", 42, message={"role": "user", "content": "This session is being continued... lorem summary"}, isCompactSummary=True, isVisibleInTranscriptOnly=True),
    base("user", 43, message={"role": "user", "content": "<system-reminder>lorem</system-reminder>"}, isMeta=True),
    base("user", 44, message={"role": "user", "content": "<command-name>/clear</command-name>\n<command-message>clear</command-message>"}),
    base("user", 45, message={"role": "user", "content": "<task-notification>\n<task-id>b1</task-id>\n<tool-use-id>toolu_x</tool-use-id>\n<status>completed</status>\n<summary>lorem</summary>\n</task-notification>"}, origin={"kind": "task-notification"}),
    text("msg_21", "Sunt in culpa.", 46),
    tool("msg_21", "toolu_21", "Bash", {"command": "sleep 100"}, 47),
    result("toolu_21", "[Request interrupted by user for tool use]", 48, error=True),
    base("user", 48, message={"role": "user", "content": [{"type": "text", "text": "[Request interrupted by user for tool use]"}]}, interruptedMessageId="msg_21"),
])

# secrets: a user message and a Bash command prefix carry secret-shaped values
write("secrets.jsonl", [
    user("use API_KEY=sk-live-loremipsum123456 and Bearer abcdefghijklmnop now, token COLLIESECRETVALUE99", 50),
    tool("msg_30", "toolu_30", "Bash", {"command": "curl -s https://lorem.example/api -H 'Authorization: Bearer zzzzlongsecretvalue' --data x=COLLIESECRETVALUE99"}, 51),
    result("toolu_30", "ok", 52),
    tool("msg_31", "toolu_31", "Bash", {"command": "echo " + "l" * 70 + " COLLIESECRETVALUE99"}, 53),
    result("toolu_31", "ok", 54),
])

# a partial last line (no newline yet)
write("partial.jsonl", [user("Lorem partial?", 60), text("msg_40", "Complete line.", 61)],
      tail=json.dumps(text("msg_40", "Not yet written whole", 62), separators=(",", ":"))[:40])
