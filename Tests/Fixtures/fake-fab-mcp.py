#!/usr/bin/python3 -I
"""Fake issue-tracker MCP server for Fab source tests: minimal MCP over stdio, one JSON object per line.
Logs `<method>`, `tools/call <tool> <arguments json>` and `env <KEY>=<value>` lines to $COLLIE_FAKE_FAB_LOG.
COLLIE_FAKE_FAB_MODE: `die-on-call` exits on the first tools/call, `die-at-start` exits before answering, `bad-json` answers list_issues with text
that is not JSON, `rpc-error` answers every tools/call with a JSON-RPC error, `tool-error` answers with isError, `no-tools` lists none.
tools/list answers two pages (cursor `p2`)."""
import json, os, sys

LOG = os.environ.get("COLLIE_FAKE_FAB_LOG")
MODE = os.environ.get("COLLIE_FAKE_FAB_MODE", "")


def log(line):
    if LOG:
        with open(LOG, "a") as f:
            f.write(line + "\n")


def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def tool(name, desc, props, required=()):
    return {"name": name, "description": desc,
            "inputSchema": {"type": "object", "properties": {p: {"type": "string"} for p in props}, "required": list(required)}}


PAGE1 = [tool("list_issues", "List issues", ["query", "team"]),
         tool("get_issue", "Get one issue", ["id"], ["id"]),
         tool("update_issue", "Update an issue", ["id", "state"], ["id"])]
PAGE2 = [tool("create_comment", "Comment on an issue", ["issueId", "body"], ["issueId", "body"]),
         tool("close_issue", "Close an issue", ["id"], ["id"]),
         tool("delete_issue", "Delete an issue", ["id"], ["id"])]

ISSUES = {"items": [{"id": "ENG-1", "title": "First", "body": "do it", "author": "maintainer-a", "version": "v1",
                     "labels": ["bug"], "url": "https://tracker.test/ENG-1"},
                    {"id": "ENG-2", "title": "Second", "author": "stranger", "version": "v1"}]}

if MODE == "die-at-start":
    sys.exit(3)

for raw in sys.stdin:
    try:
        msg = json.loads(raw)
    except ValueError:
        continue
    method, mid, params = msg.get("method"), msg.get("id"), msg.get("params") or {}
    if method != "tools/call":
        log(method)
    if method == "initialize":
        log("env FAB_SECRET=" + os.environ.get("FAB_SECRET", "") + " GH_TOKEN=" + os.environ.get("GH_TOKEN", ""))
        send({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": "2025-06-18", "capabilities": {"tools": {}},
                                                     "serverInfo": {"name": "fake-fab", "version": "1"}}})
    elif method == "tools/list":
        if MODE == "no-tools":
            send({"jsonrpc": "2.0", "id": mid, "result": {"tools": []}})
        elif params.get("cursor") == "p2":
            send({"jsonrpc": "2.0", "id": mid, "result": {"tools": PAGE2}})
        else:
            send({"jsonrpc": "2.0", "id": mid, "result": {"tools": PAGE1, "nextCursor": "p2"}})
    elif method == "tools/call":
        name, args = params.get("name"), params.get("arguments") or {}
        log("tools/call " + str(name) + " " + json.dumps(args, sort_keys=True))
        if MODE == "die-on-call":
            sys.exit(4)
        if MODE == "rpc-error":
            send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32000, "message": "boom\x1b[31m"}})
        elif MODE == "tool-error":
            send({"jsonrpc": "2.0", "id": mid, "result": {"isError": True, "content": [{"type": "text", "text": "denied\x1b[31m"}]}})
        elif name == "list_issues":
            text = "oops {" if MODE == "bad-json" else json.dumps(ISSUES)
            send({"jsonrpc": "2.0", "id": mid, "result": {"content": [{"type": "text", "text": text}]}})
        else:
            send({"jsonrpc": "2.0", "id": mid, "result": {"content": [{"type": "text", "text": "ok"}]}})
