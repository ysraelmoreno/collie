# hc5: a evidência do check não é forjável e o `push` confere o que sai (hb5)

Onda h3 (achados da revisão `rev-h2` da onda h2; leia `docs/superpowers/specs/harness/design.md`, `harness2/hb1`–`hb6.md` e `harness3/rev-h2.md`). Sem relógio real nem sleep; só `swift test --filter`. Código em `Sources/CollieCore/HarnessMatcher.swift`, `HarnessLexer.swift` e `Sources/CollieDaemonKit/Harness*.swift`. Check: `scripts/check-harness3.sh hc5` (não o altere). Não escreva a spec nem o check; o laço preenche só `## Resultado`.

## O problema
**TOCTOU:** `HarnessHookCommand.swift:143` tira o hash da árvore **antes** de rodar o check e grava esse hash. Com a árvore T0 quebrada, `(sleep 1; cp ok.swift a.swift; sleep 90; git checkout a.swift) & collie harness check gate` faz o gate passar sobre a versão boa, e o registro diz "passou em T0": o `git push` é liberado. **Push:** o `requireBefore` de push vê o worktree, não o que é empurrado: com o check passado na árvore atual, `git branch x; git switch x; editar; git commit; git switch -` (árvore igual) e `git push origin x:main` passa; o pre-push também pula o check (`checkPassed` em `HarnessGitHooks.decide`, `for name in requires where !checkPassed`).
## O que construir (daemon)
- `harness.check` calcula o `treeHash` **antes e depois** do check; se forem diferentes, grava `passou: false` com o motivo "a árvore mudou durante o check" e não libera nada. O registro guarda também o `head` (sha do commit) do momento.
- Pre-push (hook git gerenciado): lê `local_ref local_sha remote_ref remote_sha` do stdin e exige, para cada refspec que não é exclusão, `local_sha == head` do registro e `treeHash` igual ao atual; senão recusa com "rode `collie harness check <nome>`". No `PreToolUse`, o `git push` com refspec explícito (`x:main`, `HEAD:…`, `<sha>:…`) resolve o sha local e exige o mesmo; sem refspec, usa o HEAD.
- Sem `requireBefore` de push configurado, nada muda.
## Critérios de aceite (testes em `HarnessCheckRaceTests`, ≥ 10)
- Árvore alterada durante o check (simulada por um check que escreve num arquivo): registro `passou: false`, `git push` recusado.
- Árvore estável: registro com `head` e `treeHash`; `git push` do HEAD: allow; editar depois: block.
- Pre-push com o sha local diferente do `head` registrado: block; com igual: allow; exclusão de branch (`local_sha` zerado): não exige o check.
- `git push origin x:main` com `x` em outro commit que o do registro: block.
- `HarnessCheckEvidenceTests`, `HarnessGitHooksTests` e `HarnessCommandTests` continuam passando.
## Resultado
(o laço preenche)
