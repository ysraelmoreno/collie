# hc3: o binário `git-<subcomando>` conta como `git <subcomando>` (M1, M2, M6)

Onda h3 (achados da revisão `rev-h2` da onda h2; leia `docs/superpowers/specs/harness/design.md`, `harness2/hb1`–`hb6.md` e `harness3/rev-h2.md`). Sem relógio real nem sleep; só `swift test --filter`. Código em `Sources/CollieCore/HarnessMatcher.swift`, `HarnessLexer.swift` e `Sources/CollieDaemonKit/Harness*.swift`. Check: `scripts/check-harness3.sh hc3` (não o altere). Não escreva a spec nem o check; o laço preenche só `## Resultado`.

## O problema
`/Library/Developer/CommandLineTools/usr/libexec/git-core/git-push` (e o do Xcode e o do Homebrew, `…/libexec/git-core`) existe e é o mesmo programa. O matcher usa o nome do executável (`name = "git-push"`, ~:414), então não monta a forma `git push`: `git-core/git-push origin main` escapa do deny `git push*`, `git-core/git-commit --no-verify -m x` escapa da regra embutida de `--no-verify`, e `git-core/git-config alias.c 'commit --no-verify'` escapa da de alias.
## O que construir (CollieCore, puro)
- Antes de qualquer análise de forma, normalizar: executável cujo nome base começa com `git-` e o resto é um subcomando conhecido (`push`, `commit`, `config`, `checkout`, `switch`, `reset`, `merge`, `rebase`, `cherry-pick`, `am`, `apply`, `restore`, `stash`, `update-index`, `checkout-index`, `read-tree`, `hash-object`, `branch`, `tag`, `fetch`, `pull`, `clean`…) vira `git <subcomando> …args`. Vale com caminho absoluto, relativo e por `env`/`command`/`exec`/`sh -c`.
- A normalização é só do matcher: o comando não é reescrito.
## Critérios de aceite (testes em `HarnessDashedGitTests`, ≥ 8)
- `…/git-core/git-push origin main` com deny `git push*`: block; igual para `git-commit --no-verify`, `git-config alias.c …`, `git-reset --hard`.
- Por caminho relativo (`./git-push`), por `env`, por `sh -c`, depois de `&&`: block.
- `git-lfs`, `git-crypt` e `git-foo` (não subcomando do git): sem normalização, allow.
- `HarnessMatcherTests` e `HarnessEnvAliasTests` continuam passando.
## Resultado
(o laço preenche)
