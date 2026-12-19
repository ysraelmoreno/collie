#!/bin/bash
# Offline check of scripts/release-notes.sh on fixture changelogs.
# Run: scripts/ci/test-release-notes.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
N="$PWD/scripts/release-notes.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

cat > "$T/ok.md" <<'EOF'
# Changelog

## [Unreleased]

### Highlights
- **Próxima coisa**: Ainda sem versão.

### Added
- Next thing.

## [2.1.0] — 2027-01-20

Two lines of summary.

### Highlights
- **Fábrica de software**: Um fluxo de agentes num arquivo YAML. | en: **Software factory**: A flow of agents in a YAML file.

- **Só em português**: Corpo com `código` e dois-pontos: assim.
- **Com arte** [art: flow]: Desenho ao lado.

### Added
- **Factory:** the long prose.

### Fixed
- A fix.

## [2.0.1] — 2027-01-10

### Fixed
- Older fix.
EOF

mkdir -p "$T/arts/2.1.0" "$T/bin"
printf 'art 190x150\nbox a 10 10 40 30\n' > "$T/arts/2.1.0/flow.art"
# a stand-in for collie-art: refuses a file containing "bad"
printf '#!/bin/sh\n! grep -q bad "$1"\n' > "$T/bin/collie-art"; chmod +x "$T/bin/collie-art"
export ARTS="$T/arts" COLLIE_ART_CHECK="$T/bin/collie-art"
run() { CHANGELOG="$1" "$N" "${@:2}" 2>"$T/err"; }
refused() { local why="$1" f="$2"; shift 2; set +e; run "$f" "$@" > "$T/out"; local rc=$?; set -e
  [ $rc != 0 ] || fail "accepted: $why"; [ ! -s "$T/out" ] || fail "printed on refusal: $why"; [ -s "$T/err" ] || fail "no message: $why"; }

# markdown: install line, highlights, the rest without the Highlights block, sha, compare with the release below
RELEASE_SHA256=abc123 run "$T/ok.md" v2.1.0 > "$T/md" || fail "markdown: $(cat "$T/err")"
grep -qx 'Collie 2.1.0 para macOS 15+ em Apple Silicon (arm64). Assinado com Developer ID e notarizado pela Apple.' "$T/md" || fail "first line"
grep -qF 'abra `Collie-2.1.0.dmg`' "$T/md" || fail "install line"
grep -qx -- '- \*\*Fábrica de software\*\*: Um fluxo de agentes num arquivo YAML.' "$T/md" || fail "pt highlight"
grep -qx -- '- \*\*Só em português\*\*: Corpo com `código` e dois-pontos: assim.' "$T/md" || fail "second highlight"
! grep -q 'en: \|### Highlights\|Software factory\|\[art:' "$T/md" || fail "en part, art or Highlights heading leaked into markdown"
grep -qx -- '- \*\*Com arte\*\*: Desenho ao lado.' "$T/md" || fail "art highlight in markdown"
grep -qx 'Two lines of summary.' "$T/md" && grep -qx '### Fixed' "$T/md" && grep -qx -- '- A fix.' "$T/md" || fail "rest of section"
! grep -q 'Older fix\|Next thing\|## \[' "$T/md" || fail "other sections leaked"
grep -qx 'SHA-256 do dmg: `abc123`' "$T/md" || fail "sha line"
[ "$(tail -1 "$T/md")" = '**Changelog completo:** https://github.com/ysraelmoreno/collie/compare/v2.0.1...v2.1.0' ] || fail "compare link"
run "$T/ok.md" 2.1.0 | grep -q 'SHA-256' && fail "sha line without RELEASE_SHA256"

# json
run "$T/ok.md" 2.1.0 --json > "$T/j" || fail "json: $(cat "$T/err")"
jq -e '.version == "2.1.0" and .date == "2027-01-20"
  and .changelogURL == "https://github.com/ysraelmoreno/collie/releases/tag/v2.1.0"
  and (.highlights | length) == 3
  and .highlights[2] == {title: "Com arte", body_pt: "Desenho ao lado.", art: "art 190x150\nbox a 10 10 40 30\n"}
  and .highlights[0] == {title: "Fábrica de software", body_pt: "Um fluxo de agentes num arquivo YAML.",
                         title_en: "Software factory", body_en: "A flow of agents in a YAML file."}
  and .highlights[1] == {title: "Só em português", body_pt: "Corpo com `código` e dois-pontos: assim."}' "$T/j" >/dev/null \
  || fail "json fields: $(cat "$T/j")"

# unreleased: no date, compare against main
run "$T/ok.md" unreleased --json | jq -e '.version == "Unreleased" and .date == null and .highlights[0].title == "Próxima coisa"' >/dev/null || fail "unreleased json"
[ "$(run "$T/ok.md" unreleased | tail -1)" = '**Changelog completo:** https://github.com/ysraelmoreno/collie/compare/v2.1.0...main' ] || fail "unreleased compare"
# the oldest section links to its CHANGELOG
perl -pe 's/^## \[2\.0\.1\].*/## [2.0.1] — 2027-01-10\n\n### Highlights\n- **Velho**: Corpo./' "$T/ok.md" > "$T/old.md"
[ "$(run "$T/old.md" 2.0.1 | tail -1)" = '**Changelog completo:** https://github.com/ysraelmoreno/collie/blob/v2.0.1/CHANGELOG.md' ] || fail "first release link"

# refusals
mv "$T/arts/2.1.0/flow.art" "$T/flow.art"; refused "art without file" "$T/ok.md" 2.1.0 --json; mv "$T/flow.art" "$T/arts/2.1.0/flow.art"
grep -q '\[art: flow\] has no file' "$T/err" || fail "missing art message: $(cat "$T/err")"
echo bad >> "$T/arts/2.1.0/flow.art"; refused "art that does not parse" "$T/ok.md" 2.1.0
grep -q 'does not parse' "$T/err" || fail "parse message: $(cat "$T/err")"
printf 'art 190x150\nbox a 10 10 40 30\n' > "$T/arts/2.1.0/flow.art"
sed 's/\[art: flow\]/[art: Flow!]/' "$T/ok.md" > "$T/badart.md"
refused "bad art id" "$T/badart.md" 2.1.0
refused "no Highlights" "$T/ok.md" 2.0.1
refused "no Highlights (json)" "$T/ok.md" 2.0.1 --json
grep -q 'no "### Highlights"' "$T/err" || fail "message names Highlights: $(cat "$T/err")"
refused "missing section" "$T/ok.md" 9.9.9
refused "bad version" "$T/ok.md" 2.1
refused "bad option" "$T/ok.md" 2.1.0 --yaml
refused "missing changelog" "$T/nope.md" 2.1.0
sed 's/^## \[2.1.0\] — 2027-01-20$/## [2.1.0]/' "$T/ok.md" > "$T/nodate.md"
refused "release without date" "$T/nodate.md" 2.1.0
awk '/^- \*\*(Fábrica|Só em|Com arte)/ { next } 1' "$T/ok.md" > "$T/empty.md"
refused "empty Highlights" "$T/empty.md" 2.1.0
sed 's/^- \*\*Só em português\*\*: /- Só em português: /' "$T/ok.md" > "$T/plain.md"
refused "highlight without bold title" "$T/plain.md" 2.1.0
sed 's/^- \*\*Só em português\*\*: .*/- **Só em português**:   /' "$T/ok.md" > "$T/nobody.md"
refused "highlight without body" "$T/nobody.md" 2.1.0
sed 's/| en: \*\*Software factory\*\*: /| en: Software factory: /' "$T/ok.md" > "$T/badEn.md"
refused "malformed en part" "$T/badEn.md" 2.1.0
sed 's/^- \*\*Só em português\*\*: .*/  continuation line/' "$T/ok.md" > "$T/cont.md"
refused "continuation line" "$T/cont.md" 2.1.0

# the real CHANGELOG: every section that has Highlights renders
grep -o '^## \[[^]]*\]' CHANGELOG.md | sed 's/^## \[//; s/\]$//' | while read -r v; do
  [ "$v" = Unreleased ] && v=unreleased
  awk -v h="## [${v/unreleased/Unreleased}]" 'index($0, h) == 1 { on = 1; next } on && /^## \[/ { exit } on' CHANGELOG.md \
    | grep -q '^### Highlights' || continue
  # the repo's docs/whatsnew; the arts are parsed by collie-art when REAL_ART_CHECK names it
  r() { env -u ARTS CHANGELOG=CHANGELOG.md COLLIE_ART_CHECK="${REAL_ART_CHECK:-}" "$N" "$@" 2>/dev/null; }
  r "$v" >/dev/null && r "$v" --json | jq -e . >/dev/null || fail "real CHANGELOG [$v]"
done
echo "ok: release-notes.sh"
