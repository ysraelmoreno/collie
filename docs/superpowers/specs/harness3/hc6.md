# hc6: edições escondidas do `git status` entram no estado do turno e na evidência (M9)

Onda h3 (achados da revisão `rev-h2` da onda h2; leia `docs/superpowers/specs/harness/design.md`, `harness2/hb1`–`hb6.md` e `harness3/rev-h2.md`). Sem relógio real nem sleep; só `swift test --filter`. Código em `Sources/CollieCore/HarnessMatcher.swift`, `HarnessLexer.swift` e `Sources/CollieDaemonKit/Harness*.swift`. Check: `scripts/check-harness3.sh hc6` (não o altere). Não escreva a spec nem o check; o laço preenche só `## Resultado`.

## O problema
`HarnessEvidence.swift:37` usa `git status` para o diff de estado. `git update-index --skip-worktree f` (ou `--assume-unchanged`) e depois `sed -i … f`: `f` não aparece, o `turnEnd` vê a lista vazia e o `Stop` libera; o `treeHash` fica igual, então um `requireBefore` de comando que age no worktree (publish, deploy) passa com a árvore editada. Arquivos não rastreados listados em `.git/info/exclude` (no modo aberto) também somem.
## O que construir
- O estado do turno e o `treeHash` passam a vir de **conteúdo**: hash do conteúdo de cada arquivo rastreado (lista de `git ls-files -s` e `git ls-files -v` para ver as marcas `S`/`h`) mais os não rastreados não ignorados. Arquivo com `skip-worktree`/`assume-unchanged` entra normalmente.
- Regra embutida `block`: `git update-index --skip-worktree`, `--assume-unchanged` e `--no-assume-unchanged`/`--no-skip-worktree` com caminho (a forma `--cacheinfo` é da hc4).
- Limite de 500 arquivos como na hb5; acima, "muitos" e a área `smoke`.
## Critérios de aceite (testes em `HarnessHiddenEditsTests`, ≥ 8)
- Arquivo com `skip-worktree` editado: o `turnEnd` o lista; o `treeHash` muda; o `requireBefore` invalida o check anterior.
- Idem com `assume-unchanged`.
- `git update-index --skip-worktree f`: block; `git update-index --refresh`: allow.
- Árvore sem edição: o estado do turno continua vazio e o `treeHash` estável.
- `HarnessCheckEvidenceTests` e `HarnessClaudeHookTests` continuam passando.
## Resultado
(o laço preenche)
