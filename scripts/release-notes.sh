#!/bin/bash
# The GitHub Release body (markdown) or the app's whatsnew.json, from one section of CHANGELOG.md. No network.
# Usage: scripts/release-notes.sh <X.Y.Z | vX.Y.Z | unreleased> [--json]
# Env: CHANGELOG (default: the repo's CHANGELOG.md); RELEASE_SHA256 (the dmg's sha256, printed in the markdown when set);
# ARTS (default: the repo's docs/whatsnew), where `[art: id]` is <ARTS>/<X.Y.Z|unreleased>/<id>.art; COLLIE_ART_CHECK
# (the collie-art binary: every referenced file must parse; release.yml sets it, without it the files are not parsed).
# Refuses (exit 1, nothing on stdout) a missing section, a release section without its date, a section without
# `### Highlights`, a highlight line that is not `- **Título** [art: id]: corpo | en: **Title**: body` (the art and the
# en part optional), and an `[art: id]` with no file or (with COLLIE_ART_CHECK) one that does not parse.
set -euo pipefail
REPO=https://github.com/ysraelmoreno/collie
die() { echo "release-notes: $*" >&2; exit 1; }
[ $# -ge 1 ] && [ $# -le 2 ] || die "usage: $0 <X.Y.Z|unreleased> [--json]"
VER="${1#v}" JSON=0
[ "${2:-}" = "" ] || { [ "$2" = --json ] || die "unknown option $2"; JSON=1; }
CL="${CHANGELOG:-$(dirname "$0")/../CHANGELOG.md}"
[ -f "$CL" ] || die "missing $CL"
if [ "$VER" = unreleased ]; then NAME=Unreleased
else [[ "$VER" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "version \"$1\" is not X.Y.Z or unreleased"; NAME="$VER"; fi

SECTION="$(awk -v h="## [$NAME]" 'index($0, h) == 1 { on = 1; print; next } on && /^## \[/ { exit } on' "$CL")"
[ -n "$SECTION" ] || die "no \"## [$NAME]\" section in $CL"
DATE="$(head -1 <<<"$SECTION" | sed -En 's/.* ([0-9]{4}-[0-9]{2}-[0-9]{2})$/\1/p')"
[ "$NAME" = Unreleased ] || [ -n "$DATE" ] || die "\"## [$NAME]\" has no date (## [$NAME] — YYYY-MM-DD)"
# the release before this one: the next "## [X.Y.Z]" below the section, for the compare link
PREV="$(awk -v h="## [$NAME]" 'index($0, h) == 1 { on = 1; next } on && /^## \[[0-9]/ { sub(/^## \[/, ""); sub(/\].*/, ""); print; exit }' "$CL")"
HL="$(awk '/^### Highlights[[:space:]]*$/ { on = 1; next } on && /^#/ { exit } on' <<<"$SECTION")"
# the rest of the section: no heading line, no Highlights block
REST="$(awk 'NR == 1 { next } /^### Highlights[[:space:]]*$/ { skip = 1; next } skip && /^#/ { skip = 0 } !skip' <<<"$SECTION" \
  | sed -e '/./,$!d')"   # leading blank lines out; $(...) drops the trailing ones
grep -q '[^[:space:]]' <<<"$HL" || die "\"## [$NAME]\" has no \"### Highlights\" (docs/release.md, Destaques): a release is never generic"

# - **Title** [art: id]: body   with an optional " | en: **Title**: body"
item='^\*\*([^*]+)\*\*: (.*[^[:space:]].*)$'
itemArt='^\*\*([^*]+)\*\*( \[art: ([a-z0-9][a-z0-9-]*)\])?: (.*[^[:space:]].*)$'
ARTDIR="${ARTS:-$(dirname "$0")/../docs/whatsnew}/$([ "$NAME" = Unreleased ] && echo unreleased || echo "$VER")"
ITEMS=() MD=()
while IFS= read -r line; do
  [[ "$line" =~ ^[[:space:]]*$ ]] && continue
  [[ "$line" == "- "* ]] || die "highlight line is not \"- **Título**: corpo\": $line"
  pt="${line#- }" en=""
  if [[ "$pt" == *" | en: "* ]]; then en="${pt#* | en: }"; pt="${pt%% | en: *}"; fi
  [[ "$pt" =~ $itemArt ]] || die "highlight line is not \"- **Título**: corpo\": $line"
  t="${BASH_REMATCH[1]}" art="${BASH_REMATCH[3]}" b="${BASH_REMATCH[4]}" te="" be="" src=""
  if [ -n "$art" ]; then
    src="$ARTDIR/$art.art"
    [ -f "$src" ] || die "[art: $art] has no file $src"
    if [ -n "${COLLIE_ART_CHECK:-}" ]; then "$COLLIE_ART_CHECK" "$src" >/dev/null || die "[art: $art] does not parse ($src)"
    else echo "release-notes: $src not parsed (COLLIE_ART_CHECK unset)" >&2; fi
  fi
  if [ -n "$en" ]; then
    [[ "$en" =~ $item ]] || die "the \" | en:\" part is not \"**Title**: body\": $line"
    te="${BASH_REMATCH[1]}" be="${BASH_REMATCH[2]}"
  fi
  ITEMS+=("$(jq -cn --arg t "$t" --arg b "$b" --arg te "$te" --arg be "$be" --rawfile a "${src:-/dev/null}" \
    '{title: $t, body_pt: $b} + (if $te == "" then {} else {title_en: $te, body_en: $be} end)
     + (if $a == "" then {} else {art: $a} end)')")
  MD+=("- **$t**: $b")
done <<<"$HL"

if [ "$NAME" = Unreleased ]; then PAGE="$REPO/blob/main/CHANGELOG.md"; else PAGE="$REPO/releases/tag/v$VER"; fi
if [ "$JSON" = 1 ]; then
  printf '%s\n' "${ITEMS[@]}" | jq -s --indent 2 --arg v "$NAME" --arg d "$DATE" --arg u "$PAGE" \
    '{version: $v, date: (if $d == "" then null else $d end), highlights: ., changelogURL: $u}'
  exit 0
fi

if [ "$NAME" = Unreleased ]; then TITLE="Collie (ainda sem versão)" DMG="Collie-X.Y.Z.dmg" TO=main
else TITLE="Collie $VER" DMG="Collie-$VER.dmg" TO="v$VER"; fi
printf '%s\n' \
  "$TITLE para macOS 15+ em Apple Silicon (arm64). Assinado com Developer ID e notarizado pela Apple." \
  "" \
  "Instalar: abra \`$DMG\` e arraste o **Collie** para **Applications**; abra pelo \`/Applications\`." \
  "" \
  "## Destaques" \
  "" \
  "${MD[@]}" \
  "" \
  "## O que mudou" \
  "" \
  "$REST" \
  ""
[ -z "${RELEASE_SHA256:-}" ] || printf '%s\n\n' "SHA-256 do dmg: \`$RELEASE_SHA256\`"
if [ -n "$PREV" ]; then echo "**Changelog completo:** $REPO/compare/v$PREV...$TO"
else echo "**Changelog completo:** $REPO/blob/$TO/CHANGELOG.md"; fi
