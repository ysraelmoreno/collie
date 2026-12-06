#!/bin/bash
# Ratchet lint: per-file counts of risky patterns may only go down. Sources/ against scripts/ci/lint-baseline.txt,
# Tests/ (test-* rules: sleeping, polling, time limits, Date + interval) against scripts/ci/test-time-baseline.txt.
# Usage: scripts/ci/lint.sh [--tests | --update-baseline | --init-test-baseline | --no-raise [<ref>]]. LINT_ROOT overrides the repo root (test-lint.sh).
#   --tests               only the Tests/ ratchet (fast; the harness runs it on every edit of a test)
#   --update-baseline     lowers both baselines; refuses while anything is above them
#   --init-test-baseline  writes test-time-baseline.txt from the tree, only when it does not exist yet (one-time)
#   --no-raise [<ref>]    both baselines may only go down against <ref> (default HEAD): a new line or a higher count
#                         fails. The harness runs it on commit, so lowering stays free and raising stays the owner's
#                         (a hand edit committed with --no-verify). No git or no file at <ref>: skipped, said so.
set -euo pipefail
export LC_ALL=C
ROOT="${LINT_ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
MODE="${1:-}"
case "$MODE" in ""|--tests|--update-baseline|--init-test-baseline|--no-raise) ;; *) echo "lint: flag desconhecida '$MODE'" >&2; exit 2 ;; esac
WAIT='espere o evento (continuation, AsyncStream, gancho de teste, notificação), não o tempo'
TWAIT="não durma nem faça polling: injete o relógio (Clock/relógio da classe sob teste), espere o evento (continuation, AsyncStream, gancho de teste, notificação) ou compare uma razão de crescimento (expectLinear); um teste que espera tempo atrasa o build de todos"
NAMES=(sleep unsafe-concurrency force test-sleep test-poll test-timelimit test-date)
DIRS=(Sources Sources Sources Tests Tests Tests Tests)
# ponytail: test-poll names the repo's polling helpers (until/waitUntil/waitEvents); settle/poll/queued are also product names, left out.
REGEX=('Task\.sleep|\.asyncAfter\(|usleep\(|Thread\.sleep|\.sleep\((for|until):' '@unchecked Sendable|nonisolated\(unsafe\)' 'try!|as! '
       'Task\.sleep|usleep\(|Thread\.sleep|\bsleep\(|\.sleep\((for|until):|\.asyncAfter\('
       '\bwaitFor\(|\bpollUntil\(|\buntil\(|\bwaitUntil\(|\bwaitEvents\('
       '\.timeLimit\('
       'addingTimeInterval\(|timeIntervalSinceNow|Date\(timeIntervalSinceNow')
CAUSE=("$WAIT"
       "isole o estado num actor ou torne o tipo Sendable de verdade"
       "trate o erro; um regex constante vira static let com try num inicializador testado"
       "$TWAIT"
       "$TWAIT"
       "o .timeLimit do Swift Testing é cooperativo e não interrompe uma thread bloqueada: prefira não ter a espera"
       "construa instantes com o relógio injetável, não com Date() + intervalo")
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cd "$ROOT"
# count <dir> -> $T/cur.<dir>; compare against <baseline> -> $T/over.<dir>, $T/under.<dir>
count() {
  local d=$1 base=$2 i
  : > "$T/cur.$d"
  for i in "${!NAMES[@]}"; do
    [ "${DIRS[$i]}" = "$d" ] || continue
    # protoc output (*.pb.swift, *.grpc.swift; scripts/gen-emulator-grpc.sh) is the generator's, not ours: not counted
    grep -rcE --include='*.swift' --exclude='*.pb.swift' --exclude='*.grpc.swift' -- "${REGEX[$i]}" "$d" 2>/dev/null \
      | awk -F: -v r="${NAMES[$i]}" '{n=$NF; sub(/:[0-9]+$/,""); if (n>0) print r" "$0" "n}' >> "$T/cur.$d" || true
  done
  sort -o "$T/cur.$d" "$T/cur.$d"
  [ -f "$base" ] && cp "$base" "$T/base.$d" || : > "$T/base.$d"
  # over: not in baseline or above it; under: baseline has more than the tree
  awk 'FILENAME==ARGV[1]{b[$1" "$2]=$3;next} {k=$1" "$2; if(!(k in b)||$3>b[k]) print}' "$T/base.$d" "$T/cur.$d" > "$T/over.$d"
  awk 'FILENAME==ARGV[1]{c[$1" "$2]=$3;next} {k=$1" "$2; if(!(k in c)||c[k]<$3) print}' "$T/cur.$d" "$T/base.$d" > "$T/under.$d"
}
BASE="$ROOT/scripts/ci/lint-baseline.txt"
TBASE="$ROOT/scripts/ci/test-time-baseline.txt"

if [ "$MODE" = "--no-raise" ]; then
  REF="${2:-HEAD}"; rc=0
  for rel in scripts/ci/lint-baseline.txt scripts/ci/test-time-baseline.txt; do
    [ -f "$ROOT/$rel" ] || continue
    if ! git -C "$ROOT" show "$REF:$rel" > "$T/ref" 2>/dev/null; then
      echo "lint: --no-raise: $rel não existe em $REF (ou não há git); pulado" >&2; continue
    fi
    # raised: a key not at <ref>, or a count above it
    awk 'FILENAME==ARGV[1]{b[$1" "$2]=$3;next} NF>=3 {k=$1" "$2; if(!(k in b)||$3>b[k]) print}' "$T/ref" "$ROOT/$rel" > "$T/raised"
    if [ -s "$T/raised" ]; then
      echo "lint: $rel subiu em relação a $REF (a catraca só desce; subir é decisão do dono: edição à mão commitada com --no-verify):" >&2
      sed 's/^/  /' "$T/raised" >&2
      rc=1
    fi
  done
  [ "$rc" = 0 ] && echo "lint: baselines não subiram"
  exit $rc
fi

if [ "$MODE" = "--init-test-baseline" ]; then
  if [ -f "$TBASE" ]; then echo "lint: scripts/ci/test-time-baseline.txt já existe; --init-test-baseline é de uso único (a catraca só desce: --update-baseline)." >&2; exit 1; fi
  count Tests "$TBASE"; mkdir -p "$(dirname "$TBASE")"; cp "$T/cur.Tests" "$TBASE"; echo "lint: test-time-baseline.txt gravado"; exit 0
fi
count Tests "$TBASE"
if [ "$MODE" != "--tests" ]; then [ -f "$BASE" ] || : > "$BASE"; count Sources "$BASE"; fi

if [ "$MODE" = "--update-baseline" ]; then
  if [ -s "$T/over.Sources" ] || [ -s "$T/over.Tests" ]; then echo "lint: --update-baseline só abaixa números; há ocorrências novas (veja sem a flag). Subir é edição à mão do baseline (decisão do dono)." >&2; exit 1; fi
  cp "$T/cur.Sources" "$BASE"
  [ -f "$TBASE" ] && cp "$T/cur.Tests" "$TBASE"
  echo "lint: baseline atualizado"; exit 0
fi

rc=0
if [ "$MODE" != "--tests" ]; then
# feature-map: every panel is named in docs/feature-map.md. No baseline: there is no exception.
for f in Sources/ColliePlugins/*Panel.swift; do
  [ -f "$f" ] || continue
  n="$(basename "$f" .swift)"
  grep -qw -- "$n" docs/feature-map.md 2>/dev/null && continue
  echo "lint: regra 'feature-map': $f não está em docs/feature-map.md. Acrescente em \"Painéis\" uma seção que cite $n (nome na UI, para que serve, arquivos, como verificar)." >&2
  rc=1
done
# feature-tour: every panel type is named in the tour table (the card that covers it). No baseline either.
for f in Sources/ColliePlugins/*Panel.swift; do
  [ -f "$f" ] || continue
  n="$(basename "$f" .swift)"
  grep -qw -- "$n" Sources/CollieApp/FeatureTour.swift 2>/dev/null && continue
  echo "lint: regra 'feature-tour': $f não está em Sources/CollieApp/FeatureTour.swift. Acrescente \"$n\" em panels do cartão que o cobre, ou crie um cartão em FeatureTour.cards." >&2
  rc=1
done
fi
report() {
  local d=$1 base=$2 rule file n i
  if [ -s "$T/over.$d" ]; then
    while read -r rule file n; do
      for i in "${!NAMES[@]}"; do [ "${NAMES[$i]}" = "$rule" ] && break; done
      echo "lint: regra '$rule' em $file passou do baseline (agora $n)." >&2
      grep -nE -- "${REGEX[$i]}" "$file" | sed "s#^#  $file:#" >&2
      echo "  causa raiz a atacar: ${CAUSE[$i]}" >&2
    done < "$T/over.$d"
    rc=1
  fi
  if [ -s "$T/under.$d" ]; then
    echo "lint: o código tem menos ocorrências que o baseline ($base, catraca). Rode scripts/ci/lint.sh --update-baseline e commite:" >&2
    sed 's/^/  /' "$T/under.$d" >&2
    rc=1
  fi
}
[ "$MODE" = "--tests" ] || report Sources scripts/ci/lint-baseline.txt
[ -f "$TBASE" ] || { echo "lint: falta scripts/ci/test-time-baseline.txt (uso único: scripts/ci/lint.sh --init-test-baseline)." >&2; rc=1; }
report Tests scripts/ci/test-time-baseline.txt
[ "$rc" = 0 ] && echo "lint ok"
exit $rc
