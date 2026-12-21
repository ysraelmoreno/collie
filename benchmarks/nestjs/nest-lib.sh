#!/bin/sh
# Helpers of the NestJS benchmark tooling (sourced). No money in any output.

# modules_fp <dir>: one hash of what a node_modules holds (relative paths, sizes, link targets; never file contents, so it is
# cheap). The copies in every run's repo must give the same value as the source.
modules_fp() {
  python3 -I - "$1" <<'PY'
import hashlib, os, sys
root = sys.argv[1]
h = hashlib.sha256()
for dp, dn, fn in os.walk(root):
    dn.sort()
    for n in sorted(fn + [d for d in dn if os.path.islink(os.path.join(dp, d))]):
        p = os.path.join(dp, n)
        rel = os.path.relpath(p, root)
        tgt = os.readlink(p) if os.path.islink(p) else str(os.path.getsize(p))
        h.update(f"{rel}\0{tgt}\n".encode())
print(h.hexdigest())
PY
}

# helper_sample <epoch> <shepherdId>: "id name isShepherd" per terminal on stdin -> "epoch id name" for every terminal but the
# run's Shepherd (a helper summoned as a sub-Shepherd is a helper too). Arm S appends one per poll tick.
helper_sample() {
  while read -r id name isshep; do if [ -n "$id" ] && [ "$id" != "$2" ]; then echo "$1 $id $name"; fi; done
}

# drop_helper_worktrees <workdir>: the worktrees a Shepherd left under <workdir>/.worktrees, removed before the tree is
# scored (jest and jscpd would read them). Branches and their commits stay; uncommitted work in them does not count anyway.
drop_helper_worktrees() {
  [ -n "$1" ] || return 0
  git -C "$1" worktree list --porcelain | sed -n 's/^worktree //p' | while IFS= read -r w; do
    case $w in "$1"/.worktrees/*) git -C "$1" worktree remove --force "$w" || true;; esac
  done
  rm -rf "$1/.worktrees"
}

# scrub_path <PATH>: the same PATH without any directory that holds an executable named collie.
scrub_path() {
  out=""; old=$IFS; IFS=:
  for d in $1; do
    [ -n "$d" ] || continue
    [ -x "$d/collie" ] && [ ! -d "$d/collie" ] && continue
    out=${out:+$out:}$d
  done
  IFS=$old
  printf '%s' "$out"
}

# unset_collie_env: drops every COLLIE_* variable (the daemon gives each terminal its socket, token and ids).
unset_collie_env() {
  for v in $(env | sed -n 's/^\(COLLIE_[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$v"; done
}

# user_collie_config: prints a line per place of the user's own Claude config that names Collie (settings hooks, MCP servers,
# plugins). Those reach a plain claude too, whatever the terminal does; arm C is not clean while any is there.
# CLAUDE_HOME and CLAUDE_USER_JSON point at other files in tests.
user_collie_config() {
  python3 -I - "${CLAUDE_HOME:-$HOME/.claude}" "${CLAUDE_USER_JSON:-$HOME/.claude.json}" <<'PY'
import json, os, sys
home, cj = sys.argv[1:3]
def load(p):
    try:
        return json.load(open(p))
    except (OSError, ValueError):
        return {}
s = load(os.path.join(home, "settings.json"))
if "collie" in json.dumps(s.get("hooks", {})).lower(): print("settings.json hooks mention collie")
if any("collie" in k.lower() for k in (s.get("enabledPlugins") or {})): print("settings.json enables a collie plugin")
if "collie" in json.dumps(s.get("mcpServers", {})).lower(): print("settings.json mcpServers mention collie")
d = load(cj)
if any("collie" in k.lower() for k in (d.get("mcpServers") or {})): print(".claude.json has a collie MCP server (user scope)")
PY
}
