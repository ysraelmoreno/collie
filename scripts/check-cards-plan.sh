#!/usr/bin/env bash
# Checks of the agent-cards planning wave (docs/superpowers/specs/cards-plan/cp-*.md): scripts/check-cards-plan.sh cp-1
# Docs only: no swift, no git history.
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?cp-1}"
case "$ID" in
  cp-1)
    python3 - <<'PY'
import re, pathlib
p = pathlib.Path("docs/superpowers/specs/cards-1/cd1-1.md")
assert p.exists(), "falta docs/superpowers/specs/cards-1/cd1-1.md"
t = p.read_text()
for h in ["## O problema", "## O que construir", "## Schema v1", "## Erros", "## Critérios de aceite", "## Resultado"]:
    assert re.search("^" + re.escape(h), t, re.M), f"falta a seção {h}"
res = t.split("## Resultado", 1)[1].strip()
assert res == "(o laço preenche)", "## Resultado deve ter só '(o laço preenche)'"
schema = t.split("## Schema v1", 1)[1].split("\n## ", 1)[0]
for n in ["text", "status", "list", "table", "code", "progress", "chart", "form", "buttons", "checklist", "process"]:
    assert re.search(r"`%s`" % n, schema), f"o schema não descreve o nó `{n}`"
for a in ["notify-agent", "process.start", "process.stop", "process.restart", "open-url", "copy", "dismiss"]:
    assert f"`{a}`" in schema, f"o schema não descreve a ação `{a}`"
assert "65536" in t or "64 KiB" in t, "falta o limite de 64 KiB"
for host in ["127.0.0.1", "localhost", "::1"]:
    assert host in schema, f"open-url: falta o host {host}"
assert re.search(r"U\+202[AE]", t) and re.search(r"U\+206[69]", t), "faltam os intervalos bidi"
errs = t.split("## Erros", 1)[1].split("\n## ", 1)[0]
codes = set(re.findall(r"`(card\.[a-z_]+)`", errs))
assert len(codes) >= 14, f"{len(codes)} códigos de erro, pede >= 14"
assert re.search(r"\|\s*pt\s*\|", errs) and re.search(r"\|\s*en\s*\|", errs), "a tabela de erros precisa das colunas pt e en"
rows = [l for l in errs.splitlines() if re.search(r"`card\.[a-z_]+`", l) and l.count("|") >= 4]
assert len(rows) >= 14, f"{len(rows)} linhas de erro com pt e en, pede >= 14"
m = re.search(r"CardSpecTests[^\n]*>=\s*(\d+)", t)
assert m and int(m.group(1)) >= 20, "critérios: 'CardSpecTests, >= N' com N >= 20"
crit = t.split("## Critérios de aceite", 1)[1].split("\n## ", 1)[0]
for k in ["127.0.0.1@evil.com", "localhost.evil.com", "javascript:", "file://"]:
    assert k in crit, f"critérios: falta o caso hostil {k}"
s = pathlib.Path("scripts/check-cards-1.sh")
assert s.exists(), "falta scripts/check-cards-1.sh"
st = s.read_text()
assert "suite CardSpecTests" in st and "swift_min" in st and "cd1-1)" in st, "check-cards-1.sh: falta suite/swift_min/cd1-1"
assert "--filter CardSpecTests" in st, "check-cards-1.sh: falta --filter CardSpecTests"
assert "SandboxGrantTests" not in st, "check-cards-1.sh não pode citar SandboxGrantTests"
assert int(m.group(1)) == int(re.search(r"swift_min\s+(\d+)", st).group(1)), "o mínimo do check difere do da spec"
PY
    [ -x scripts/check-cards-1.sh ] || { echo "scripts/check-cards-1.sh não é executável" >&2; exit 1; }
    bash -n scripts/check-cards-1.sh
    if out=$(scripts/check-cards-1.sh cd1-1 2>&1); then echo "check-cards-1.sh cd1-1 já passa: deve começar vermelho" >&2; exit 1; fi
    echo "$out" | grep -q "falta a suíte CardSpecTests" || { echo "check-cards-1.sh deve falhar por faltar a suíte: $out" >&2; exit 1; }
    ;;
  cp-2)
    python3 - <<'PY'
import re, pathlib
p = pathlib.Path("docs/superpowers/specs/cards-1/plano.md")
assert p.exists(), "falta docs/superpowers/specs/cards-1/plano.md"
t = p.read_text()
words = len(t.split())
assert words <= 1100, f"{words} palavras, pede no máximo 1100"
secs = ["## Fatia 2: daemon", "## Fatia 3: renderer SwiftUI", "## Fatia 4: card process", "## Fatia 5: escape HTML", "## Perguntas ao dono", "## Resultado"]
for h in secs:
    assert re.search("^" + re.escape(h), t, re.M), f"falta a seção {h}"
for h in secs[:4]:
    body = t.split(h, 1)[1].split("\n## ", 1)[0]
    assert "### Riscos" in body, f"{h}: falta ### Riscos"
    risks = body.split("### Riscos", 1)[1]
    assert len(re.findall(r"^\s*(?:-|\d+\.)\s+\S", risks, re.M)) >= 2, f"{h}: pede >= 2 riscos"
q = t.split("## Perguntas ao dono", 1)[1].split("\n## ", 1)[0]
assert len(re.findall(r"^\d+\.\s+\S", q, re.M)) >= 4, "pede >= 4 perguntas numeradas"
assert t.split("## Resultado", 1)[1].strip() == "(o laço preenche)", "## Resultado deve ter só '(o laço preenche)'"
PY
    ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
