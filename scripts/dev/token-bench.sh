#!/bin/sh
# How many tokens Collie itself costs an agent (tokens ~ bytes/4).
#
#   scripts/dev/token-bench.sh static   fixed and per-call sizes, measured on an isolated daemon (COLLIE_DEV_ROOT,
#                                       default /tmp/collie-tokens) with fake claude/codex/cursor-agent terminals and
#                                       60 synthetic memories; starts and stops that daemon itself
#   scripts/dev/token-bench.sh logs     usage numbers from local Claude transcripts and Codex rollouts of the last
#                                       DAYS days (default 30): sizes and token counts only, never text
#
# RULES_FILE=<md> static: also put that file in the test project's .collie/rules.md (Rules.md layer).
set -eu
here=$(cd "$(dirname "$0")/../.." && pwd)
export COLLIE_DEV_ROOT=${COLLIE_DEV_ROOT:-/tmp/collie-tokens}
ROOT=$COLLIE_DEV_ROOT
ISO="$here/scripts/dev/run-isolated.sh"
C="$here/.build/debug/collie"

static() {
  started=0
  if ! "$ISO" status | grep -q '^running'; then "$ISO" start >/dev/null; started=1; fi
  cli() { "$ISO" cli "$@"; }
  OUT=$ROOT/bench; PROJ=$ROOT/proj; FAKE=$ROOT/fake
  rm -rf "$OUT" "$FAKE"; mkdir -p "$OUT" "$FAKE" "$PROJ"
  if [ ! -d "$PROJ/.git" ]; then
    (cd "$PROJ" && git init -q && echo bench > README.md && git add README.md && git -c user.name=b -c user.email=b@b commit -qm init)
    python3 -I - "$PROJ" <<'EOF' | while IFS='	' read -r subj title body; do cli memory save --kind decision --subject "$subj" --title "$title" --repo "$PROJ" "$body" >/dev/null; done
import random, sys
random.seed(7)
w = ("memory search index store hook prompt session daemon socket terminal paddock sandbox agent codex cursor claude "
     "rules orientation token budget cache stale pull merge branch worktree test flaky timeout retry queue lock "
     "panel plugin canvas design export import schema migration config build release tag signature keychain").split()
for i in range(60):
    title = " ".join(random.choice(w) for _ in range(9)).capitalize()
    body = " ".join(random.choice(w) for _ in range(150))[:900]
    print(f"bench-{i}\t{title}\t{body}")
EOF
  fi
  [ -n "${RULES_FILE:-}" ] && mkdir -p "$PROJ/.collie" && cp "$RULES_FILE" "$PROJ/.collie/rules.md"

  cat > "$FAKE/probe" <<EOF
#!/bin/bash
C='$C'; OUT='$OUT'
EOF
  cat >> "$FAKE/probe" <<'EOF'
A=$(basename "$0"); O=$OUT/$A; mkdir -p "$O"
printf '%s' "$*" | wc -c > "$O/argv.bytes"
prev=
for a in "$@"; do
  case $a in developer_instructions=*) printf '%s' "${a#developer_instructions=}" > "$O/launch-developer_instructions.txt";; esac
  [ "$prev" = --plugin-dir ] && cat "$a"/rules/*.mdc > "$O/launch-cursor-rules.txt" 2>/dev/null
  [ "$prev" = --append-system-prompt-file ] && cp "$a" "$O/launch-append-system-prompt.txt"
  prev=$a
done
init='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"bench","version":"0"}}}'
task='{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"memory_task","arguments":{"task":"fix the stale memory search after a pull"}}}'
{ printf '%s\n' "$init" '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' "$task"; sleep 4; } | "$C" mcp > "$O/mcp.jsonl" 2>/dev/null
tp="$OUT/$A.transcript.jsonl"
case $A in
claude)
  printf '{"hook_event_name":"SessionStart","source":"startup","session_id":"bench","transcript_path":"%s"}' "$tp" | "$C" hook claude-session-start > "$O/hook-sessionstart.json"
  printf '{"hook_event_name":"UserPromptSubmit","prompt":"fix the stale memory search after a pull, check the hook budget","session_id":"bench","transcript_path":"%s"}' "$tp" | "$C" hook claude-prompt > "$O/hook-prompt.json" ;;
cursor-agent)
  printf '{"session_id":"bench","transcript_path":"%s"}' "$tp" | "$C" hook cursor-session-start > "$O/hook-sessionstart.json" ;;
esac
if [ "$A" = claude ]; then
  i=0; until [ -f "$OUT/go" ]; do i=$((i+1)); [ $i -gt 100 ] && break; sleep 0.2; done
  "$C" list > "$O/call-list.txt" 2>&1
  "$C" check peer > "$O/call-check.txt" 2>&1
  "$C" check peer --lines 50 > "$O/call-check-50.txt" 2>&1
  "$C" check peer --screen > "$O/call-check-screen.txt" 2>&1
  "$C" memory search memory search stale pull > "$O/call-memory-search.txt" 2>&1
  "$C" memory context > "$O/call-memory-context.txt" 2>&1
  "$C" memory checklist > "$O/call-memory-checklist.txt" 2>&1
  "$C" work status > "$O/call-work-status.txt" 2>&1
  "$C" --help > "$O/call-help.txt" 2>&1
  for g in memory work summon ask; do "$C" $g --help > "$O/call-help-$g.txt" 2>&1; done
fi
touch "$O/done"; exec sleep 600
EOF
  chmod +x "$FAKE/probe"
  for a in claude codex cursor-agent; do ln -sf probe "$FAKE/$a"; done

  for t in t-claude t-codex t-cursor-agent peer; do cli admin kill "$t" >/dev/null 2>&1 || true; done
  cli admin spawn peer --preset custom --command "while :; do ls -la /usr/bin | head -40; sleep 2; done" --cwd "$PROJ" >/dev/null
  for a in claude codex cursor-agent; do
    cli admin spawn "t-$a" --preset custom --command "$FAKE/$a" --cwd "$PROJ" >/dev/null
  done
  sleep 3; cli admin leash t-claude peer >/dev/null; touch "$OUT/go"
  i=0; until [ -f "$OUT/claude/done" ] && [ -f "$OUT/codex/done" ] && [ -f "$OUT/cursor-agent/done" ]; do
    i=$((i+1)); [ $i -gt 120 ] && { echo "token-bench: probes did not finish" >&2; break; }; sleep 0.5
  done
  for t in t-claude t-codex t-cursor-agent peer; do cli admin kill "$t" >/dev/null 2>&1 || true; done
  [ $started = 1 ] && "$ISO" stop >/dev/null
  python3 -I - "$OUT" <<'EOF'
import json, os, sys
out = sys.argv[1]
def size(p):
    try: return os.path.getsize(p)
    except OSError: return None
def row(item, agent, b, when):
    if b is None: return
    print(f"{item:42} {agent:8} {b:8,} {b//4:7,}  {when}")
print(f"{'item':42} {'agent':8} {'bytes':>8} {'~tokens':>7}  when")
for a, name in (("claude", "claude"), ("codex", "codex"), ("cursor-agent", "cursor")):
    d = f"{out}/{a}"
    row("launch: developer_instructions (orient.+rules)", name, size(f"{d}/launch-developer_instructions.txt"), "session")
    row("launch: cursor plugin rules (orientation)", name, size(f"{d}/launch-cursor-rules.txt"), "session")
    row("launch: --append-system-prompt (Rules.md)", name, size(f"{d}/launch-append-system-prompt.txt"), "session")
    rep = {}
    for l in open(f"{d}/mcp.jsonl"):
        try: o = json.loads(l)
        except ValueError: continue
        if "id" in o: rep[o["id"]] = o
    ins = rep.get(1, {}).get("result", {}).get("instructions", "")
    row("mcp: initialize instructions", name, len(ins.encode()), "session")
    tools = rep.get(2, {}).get("result", {}).get("tools", [])
    row(f"mcp: tools/list ({len(tools)} tools)", name, len(json.dumps(tools, separators=(',', ':')).encode()), "session")
    if a == "claude":
        names = sum(len(("mcp__collie__" + t["name"]).encode()) + 1 for t in tools)
        row("mcp: deferred names only (Claude Code)", name, names, "session")
        big = sorted(tools, key=lambda t: -len(json.dumps(t)))[:5]
        for t in big: row(f"  tool schema {t['name']}", name, len(json.dumps(t, separators=(',', ':')).encode()), "on ToolSearch")
    r3 = rep.get(3, {}).get("result")
    if r3 and not r3.get("isError"): row("mcp: memory_task reply", name, len(json.dumps(r3["content"][0]["text"]).encode()), "per task")
    for h, when in (("hook-sessionstart", "session (+compact)"), ("hook-prompt", "prompt")):
        p = f"{d}/{h}.json"
        if size(p):
            raw = open(p).read().strip()
            try:
                o = json.loads(raw); ctx = (o.get("hookSpecificOutput") or {}).get("additionalContext") or o.get("additional_context") or raw
            except ValueError: ctx = raw
            row(f"hook: {h} context", name, len(ctx.encode()), when)
    for f in sorted(os.listdir(d)):
        if f.startswith("call-"): row(f"cli: {f[5:-4]}", name, size(f"{d}/{f}"), "per call")
EOF
}

logs() {
  python3 -I - "${DAYS:-30}" <<'EOF'
import glob, json, os, re, statistics, sys, time, collections
days = float(sys.argv[1]); since = time.time() - days * 86400
home = os.path.expanduser("~")
files = [f for f in glob.glob(f"{home}/.claude/projects/*/*.jsonl") if os.path.getmtime(f) >= since]
sessions = []
cli_re = re.compile(r"(?:^|[;&|]\s*|\s)(?:\S*/)?collie\s+((?:memory|work|lot|panel|bay|field|paddock|card|design|artifact|app|comment|access|harness)\s+[a-z-]+|[a-z-]+)")
calls = collections.defaultdict(list); runs = collections.defaultdict(list); fails = collections.Counter()
for f in files:
    with open(f, "rb") as fh:
        if b"claude-session-start" not in fh.read(): continue
    s = dict(api=0, ctx_written=0, ctx_read=0, out=0, peak=0, prompts=0, start=0, prompt_ctx=0, prompt_hits=0, mcp_instr=0, tool_bytes=0, tool_calls=0, stop_block=0, deferred=0)
    seen, uses = set(), {}
    for l in open(f, errors="replace"):
        try: o = json.loads(l)
        except ValueError: continue
        t = o.get("type"); a = o.get("attachment")
        if t == "assistant":
            m = o.get("message") or {}
            u = m.get("usage")
            if u and m.get("id") not in seen:
                seen.add(m.get("id")); s["api"] += 1
                w = u.get("input_tokens", 0) + u.get("cache_creation_input_tokens", 0); r = u.get("cache_read_input_tokens", 0)
                s["ctx_written"] += w; s["ctx_read"] += r; s["out"] += u.get("output_tokens", 0); s["peak"] = max(s["peak"], w + r)
            for c in m.get("content") or []:
                if isinstance(c, dict) and c.get("type") == "tool_use":
                    n, inp = c.get("name", ""), c.get("input") or {}
                    if n.startswith("mcp__collie__"): uses[c.get("id")] = "mcp " + n[13:]
                    elif n == "Bash":
                        mm = cli_re.search(inp.get("command", "") or "")
                        if mm and re.search(r"(?:^|\s|/)collie\s", inp.get("command", "")): uses[c.get("id")] = "cli " + mm.group(1)
        elif t == "user":
            mc = (o.get("message") or {}).get("content")
            if not o.get("isMeta") and (isinstance(mc, str) or (isinstance(mc, list) and mc and all(isinstance(c, dict) and c.get("type") == "text" for c in mc))): s["prompts"] += 1
            for c in (o.get("message") or {}).get("content") or []:
                if isinstance(c, dict) and c.get("type") == "tool_result" and c.get("tool_use_id") in uses:
                    b = len(json.dumps(c.get("content"), ensure_ascii=False).encode())
                    s["tool_bytes"] += b; s["tool_calls"] += 1; calls[uses[c["tool_use_id"]]].append(b)
        elif isinstance(a, dict):
            at, ev = a.get("type"), a.get("hookEvent")
            if at == "hook_success" and ev == "SessionStart" and "claude-session-start" in (a.get("command") or ""):
                out = a.get("stdout") or ""
                try: out = json.loads(out)["hookSpecificOutput"]["additionalContext"]
                except Exception: pass
                s["start"] += len(out.encode()); runs[a.get("hookName")].append(len(out.encode()))
            elif ev == "SessionStart" and at in ("hook_non_blocking_error", "hook_cancelled") and "claude-session-start" in (a.get("command") or ""):
                fails[at] += 1
            elif at == "hook_additional_context" and ev == "UserPromptSubmit":
                txt = "\n".join(x if isinstance(x, str) else json.dumps(x) for x in (a.get("content") or []))
                if "Collie" in txt:
                    s["prompt_hits"] += 1; s["prompt_ctx"] += sum(len(x.encode()) for x in (a.get("content") or []) if isinstance(x, str) and "Collie" in x)
            elif at == "mcp_instructions_delta" and "collie" in (a.get("addedNames") or []):
                s["mcp_instr"] += sum(len(json.dumps(b).encode()) for b in (a.get("addedBlocks") or []) if "collie" in json.dumps(b)[:200].lower())
            elif at == "deferred_tools_record":
                s["deferred"] = max(s["deferred"], sum(len(e.encode()) + 1 for e in (x if isinstance(x, str) else (x.get("name") or "") for x in (a.get("entries") or [])) if e.startswith("mcp__collie__")))
            elif at == "hook_blocking_error" and ev == "Stop":
                s["stop_block"] += len(json.dumps(a.get("blockingError"), ensure_ascii=False).encode())
    if s["api"]: sessions.append(s)
def med(k): v = [x[k] for x in sessions]; return int(statistics.median(v)) if v else 0
def tot(k): return sum(x[k] for x in sessions)
print(f"claude: {len(sessions)} Collie sessions (SessionStart ran 'collie hook claude-session-start'), last {days:g} days")
print(f"  API calls {tot('api'):,}; context written (input+cache_creation) {tot('ctx_written'):,} tok; cache reads {tot('ctx_read'):,} tok; output {tot('out'):,} tok")
print(f"  per session median: calls {med('api')}, prompts {med('prompts')}, written {med('ctx_written'):,} tok, peak context {med('peak'):,} tok")
col = {k: tot(k) for k in ("start", "prompt_ctx", "mcp_instr", "deferred", "tool_bytes", "stop_block")}
for k, v in col.items(): print(f"  collie {k:11} {v:12,} B  ~{v//4:10,} tok  ({100*v/4/max(1,tot('ctx_written')):.2f}% of context written)")
hits = tot("prompt_hits")
print(f"  prompt hook: {hits:,} Collie blocks over {tot('prompts'):,} user prompts, mean {tot('prompt_ctx')//max(1,hits):,} B")
for k, v in sorted(runs.items()): v.sort(); print(f"  {k}: {len(v)} runs, median {v[len(v)//2]:,} B, p90 {v[int(len(v)*.9)]:,} B")
print(f"  SessionStart runs that failed or timed out (no context delivered): {dict(fails)}")
print("  collie tool results by command (calls, median B, p90 B, total B):")
for k, v in sorted(calls.items(), key=lambda kv: -sum(kv[1]))[:20]:
    v.sort(); print(f"    {k:28} {len(v):6} {v[len(v)//2]:8,} {v[int(len(v)*.9)]:8,} {sum(v):12,}")
cx = [f for f in glob.glob(f"{home}/.codex/sessions/**/*.jsonl", recursive=True) if os.path.getmtime(f) >= since]
n = first = tot_in = cached = outp = collie = 0
for f in cx:
    last = None; fi = None; cc = 0
    for l in open(f, errors="replace"):
        try: o = json.loads(l)
        except ValueError: continue
        p = o.get("payload") if isinstance(o.get("payload"), dict) else {}
        if p.get("type") == "token_count" and p.get("info"):
            last = p["info"].get("total_token_usage"); fi = fi or (p["info"].get("last_token_usage") or {}).get("input_tokens")
        if p.get("type") in ("function_call", "custom_tool_call") and "collie" in (p.get("name") or ""): cc += 1
    if last:
        n += 1; first += fi or 0; tot_in += last.get("input_tokens", 0); cached += last.get("cached_input_tokens", 0); outp += last.get("output_tokens", 0); collie += cc
print(f"codex: {n} rollouts with usage; input {tot_in:,} tok (cached {cached:,}); output {outp:,}; mean first-call input {first//max(1,n):,} tok; collie tool calls {collie}")
EOF
}

case ${1:-} in
static) static ;;
logs) logs ;;
*) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
