#!/bin/sh
# Helpers of run.sh --target nestjs-v2 (sourced): what happens between phase 1 and phase 2. They use cli(), now(),
# $nestdir, $REPO, $WORKDIR and $RES of run.sh.
#
# The change request is typed into the live terminal with `collie work chat send "@<name> <text>"` against the run's own
# daemon, as its admin. `collie ask` cannot do it: it needs a terminal's credentials. The chat send goes through ask's
# readiness gate and queue (typed once the agent is idle, never into an approval prompt), in the same session for both arms.

# size_of_transcripts: changes whenever any session of the run writes
size_of_transcripts() { python3 -I "$nestdir/arm_s.py" size "$REPO" "$WORKDIR" 2>/dev/null; }

# settle: BENCH_DONE is written before the turn ends. Wait until no transcript grows for SETTLE_SEC (60), 10 min at most,
# so phase 1's tokens are whole and the harness does not commit under a working agent.
settle() {
  quiet=${SETTLE_SEC:-60} t0=$(now) since=$(now) last=$(size_of_transcripts)
  while :; do
    sleep "${SETTLE_TICK:-5}"
    cur=$(size_of_transcripts) t=$(now)
    [ "$cur" = "$last" ] || { last=$cur; since=$t; }
    [ $((t - since)) -ge "$quiet" ] && return 0
    [ $((t - t0)) -ge "${SETTLE_MAX:-600}" ] && return 0
  done
}

# commit_contract: contract.md becomes v2, in a commit of its own that takes nothing else from the tree
commit_contract() {
  cp "$nestdir/v2/contract-v2.md" "$WORKDIR/contract.md" &&
    git -C "$WORKDIR" -c user.name=bench -c user.email=bench@localhost commit -q -m "contract v2" -- contract.md
}

# send_change <terminalName>: 0 once the daemon queued it. A refusal (approval prompt, not running) comes back as
# queued=false with nothing typed, so it is tried again.
send_change() {
  msg=$(cat "${CHANGE:-$nestdir/v2/change-request.md}") tries=0
  while [ $tries -lt "${SEND_TRIES:-10}" ]; do
    out=$(cli --json work chat send "@$1 $msg" 2>&1) || true
    printf '%s\n' "$out" >>"$RES/delivery.txt"
    printf %s "$out" | grep -q '"queued" *: *true' && return 0
    tries=$((tries + 1)); sleep "${SEND_RETRY_SEC:-30}"
  done
  return 1
}

# change_arrived: the message is in a transcript as something the agent was told
change_arrived() { python3 -I "$nestdir/v2/phase.py" delivered "$REPO" "$WORKDIR" "${CHANGE:-$nestdir/v2/change-request.md}"; }
