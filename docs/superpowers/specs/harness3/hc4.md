# hc4: `protect` vigia o resultado, não só a forma do comando (M3, M4, M5)

Onda h3 (achados da revisão `rev-h2` da onda h2; leia `docs/superpowers/specs/harness/design.md`, `harness2/hb1`–`hb6.md` e `harness3/rev-h2.md`). Sem relógio real nem sleep; só `swift test --filter`. Código em `Sources/CollieCore/HarnessMatcher.swift`, `HarnessLexer.swift` e `Sources/CollieDaemonKit/Harness*.swift`. Check: `scripts/check-harness3.sh hc4` (não o altere). Não escreva a spec nem o check; o laço preenche só `## Resultado`.

## O problema
`protect` é uma rede léxica: passam `ln scripts/ci/lint.sh /tmp/l && echo 'exit 0' > /tmp/l` (hard link; o alvo do `ln` é só o último operando, ~:648, e `/tmp` fica fora do root; `realpath` não vê hard link), `ln -sf scripts/ci/lint.sh l; echo x > l` (o link ainda não existe na análise), e o encanamento do git: `git update-index --cacheinfo …` + `git checkout-index -f scripts/ci/gate.sh`, `git reset --hard <rev>`, `git stash pop`, `git merge/cherry-pick/am`, `git switch <branch>` (`addWrites "git"` só cobre `checkout/restore/apply`, ~:710). `python -c open(...)` e outros escritores também ficam fora.
## O que construir
- **Léxico (CollieCore):** a **fonte** de `ln` (com e sem `-s`) que casa um caminho protegido conta como escrita (recusa); dentro do mesmo comando composto, um link criado por `ln -s` passa a valer como apelido do alvo para as escritas seguintes. `update-index`, `checkout-index`, `read-tree` e `hash-object -w` com um caminho protegido: block.
- **Resultado (daemon):** o `turnEnd` (Claude `Stop`, Cursor ocioso) e o `harness.check` comparam os arquivos protegidos com a **base da harness** (conteúdo, por hash, contra o commit-base do pin, não contra o início do turno). Se algum arquivo protegido mudou (qualquer escritor), o resultado é a decisão do `protect` da harness (`block` bloqueia o `Stop`; `ask`/`advisory` avisam com o nome do arquivo), com a mensagem "arquivo protegido alterado: <arquivo>". Para `reset --hard`, `stash pop`, `merge`, `cherry-pick`, `am`, `switch` e escritores arbitrários, é esta a rede.
- Sem `protect` configurado, nada muda (custo zero).
## Critérios de aceite (testes em `HarnessProtectOutcomeTests`, ≥ 10)
- Hard link com fonte protegida e escrita no link: block no léxico; `ln -s` + escrita no mesmo comando composto: block.
- `update-index`/`checkout-index`/`read-tree`/`hash-object -w` com caminho protegido: block; sem caminho protegido: allow.
- Arquivo protegido alterado por um escritor que o léxico não vê (simulado): o `turnEnd` acusa pelo nome do arquivo; em `block`, o `Stop` bloqueia; em `advisory`, avisa.
- Arquivo protegido igual ao da base: nada acusado. Sem `protect`: nenhuma leitura de arquivo.
- `HarnessMatcherTests`, `HarnessPathTests`, `HarnessClaudeHookTests` e `HarnessCursorHookTests` continuam passando.
## Resultado
(o laço preenche)
