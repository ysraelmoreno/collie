#!/bin/bash
# Real-clock inventory of Tests/ (spec ci-perf/p3-0): per test file, counts each Tests/ ratchet pattern of
# scripts/ci/lint.sh (test-sleep, test-poll, test-timelimit, test-date; read from lint.sh, never copied) and crosses
# it with scripts/ci/test-durations.tsv (CI seconds per suite). Writes docs/ci-clock-inventory.md, sorted by the CI
# seconds of the file's suites (desc). Deterministic: two runs give the same file.
# Usage: scripts/ci/clock-inventory.sh [<out>]. INVENTORY_ROOT overrides the tree (test-clock-inventory.sh).
set -euo pipefail
export LC_ALL=C
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="${INVENTORY_ROOT:-$(cd "$HERE/../.." && pwd)}"
OUT="${1:-$ROOT/docs/ci-clock-inventory.md}"
DUR="$ROOT/scripts/ci/test-durations.tsv"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

# The pattern list lives only in lint.sh: take its NAMES/DIRS/REGEX arrays (the block before CAUSE=).
sed -n '/^NAMES=(/,/^CAUSE=(/p' "$HERE/lint.sh" | sed '$d' > "$T/patterns.sh"
grep -q '^REGEX=(' "$T/patterns.sh" || { echo "clock-inventory: não achei NAMES/DIRS/REGEX em lint.sh" >&2; exit 1; }
# shellcheck disable=SC1091
. "$T/patterns.sh"
RULES=()
cd "$ROOT"
: > "$T/counts"; : > "$T/keys"
for i in "${!NAMES[@]}"; do
  [ "${DIRS[$i]}" = "Tests" ] || continue
  RULES+=("${NAMES[$i]}")
  # same grep as lint.sh's count(): matching lines per file
  grep -rcE --include='*.swift' -- "${REGEX[$i]}" Tests 2>/dev/null \
    | awk -F: -v r="${NAMES[$i]}" '{n=$NF; sub(/:[0-9]+$/,""); if (n>0) print r"\t"$0"\t"n}' >> "$T/counts" || true
done
[ "${#RULES[@]}" -gt 0 ] || { echo "clock-inventory: lint.sh não tem regras de Tests/" >&2; exit 1; }

# suites declared in each file (struct/class/enum/actor at line start, attributes allowed), keyed Module.Name
grep -rHoE --include='*.swift' \
  '^[[:space:]]*(@[A-Za-z]+(\([^)]*\))?[[:space:]]+)*((final|public|internal|private|fileprivate|nonisolated)[[:space:]]+)*(struct|class|enum|actor)[[:space:]]+[A-Za-z_][A-Za-z0-9_]*' \
  Tests 2>/dev/null \
  | awk -F: '{f=$1; n=split($0,w,/[[:space:]]+/); split(f,p,"/"); print f"\t"p[2]"."w[n]}' | sort -u > "$T/decls" || true
[ -f "$DUR" ] && grep -v '^#' "$DUR" > "$T/dur" || : > "$T/dur"

RULELIST="$(IFS=,; echo "${RULES[*]}")"
SRC="$(head -1 "$DUR" 2>/dev/null | sed -n 's/^#[^(]*(\(.*\))[^)]*$/\1/p')"
awk -F'\t' -v rules="$RULELIST" -v src="$SRC" -v kf="$T/keys" '
  FILENAME==ARGV[1] { sec[$1]=$2; next }
  FILENAME==ARGV[2] { if ($2 in sec) { s=$2; sub(/^[^.]*\./,"",s); su[$1]=(su[$1]?su[$1]", ":"")s; secs[$1]+=sec[$2] } next }
  { c[$2,$1]=$3; files[$2]=1; tot[$1]+=$3; all[$2]+=$3 }
  END {
    nr=split(rules,R,",")
    print "# Inventário do relógio real nos testes"
    print ""
    print "Gerado por `scripts/ci/clock-inventory.sh` (spec ci-perf/p3-0); não edite à mão, rode o script de novo."
    print "Padrões: os de `Tests/` em `scripts/ci/lint.sh` (catraca, baseline `scripts/ci/test-time-baseline.txt`)."
    print "Segundos: soma das suítes do arquivo em `scripts/ci/test-durations.tsv`" (src!=""?" (" src ")":"") "."
    print ""
    print "## Totais por padrão"
    print ""
    print "| padrão | ocorrências |"
    print "|---|---|"
    for (i=1;i<=nr;i++) print "| " R[i] " | " (tot[R[i]]+0) " |"
    print ""
    print "## Arquivos, por segundos de CI (desc)"
    print ""
    h="| arquivo | suítes | segundos"; d="|---|---|---"
    for (i=1;i<=nr;i++) { h=h" | "R[i]; d=d"|---" }
    print h " | total |"; print d "|---|"
    for (f in files) {
      line="| " f " | " (f in su ? su[f] : "—") " | " sprintf("%.1f", secs[f]+0)
      for (i=1;i<=nr;i++) line=line" | "(c[f,R[i]]+0)
      printf "%012.1f\t%08d\t%s\t%s\n", secs[f]+0, 99999999-all[f], f, line " | " all[f] " |" > kf
    }
  }' "$T/dur" "$T/decls" "$T/counts" > "$T/head"
# order: seconds desc, then total desc, then path
sort -t$'\t' -k1,1r -k2,2 -k3,3 "$T/keys" | cut -f4 > "$T/rows"
mkdir -p "$(dirname "$OUT")"
cat "$T/head" "$T/rows" > "$OUT"
echo "clock-inventory: $(wc -l < "$T/rows" | tr -d ' ') arquivos em ${OUT#"$ROOT"/}"
