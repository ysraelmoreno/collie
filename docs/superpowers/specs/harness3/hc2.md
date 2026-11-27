# hc2: as outras formas de zerar o env do git também são recusadas (M1)

Onda h3 (achados da revisão `rev-h2` da onda h2; leia `docs/superpowers/specs/harness/design.md`, `harness2/hb1`–`hb6.md` e `harness3/rev-h2.md`). Sem relógio real nem sleep; só `swift test --filter`. Código em `Sources/CollieCore/HarnessMatcher.swift`, `HarnessLexer.swift` e `Sources/CollieDaemonKit/Harness*.swift`. Check: `scripts/check-harness3.sh hc2` (não o altere). Não escreva a spec nem o check; o laço preenche só `## Resultado`.

## O problema
`builtIns` (`HarnessMatcher.swift`, ~:217) só trata como alteração do env atribuição e `export/declare/typeset/readonly/local/unset`. Passam: `read GIT_CONFIG_COUNT <<< 0; git commit`, `printf -v GIT_CONFIG_COUNT 0; git commit`, `let GIT_CONFIG_COUNT=0`, `for GIT_CONFIG_COUNT in 0; do git commit -m x; done` (`for` não está nas palavras-chave), `exec -c git commit` (o `-c` limpa o env e não marca `envCleared`; `wrappers["exec"]=["-a"]`, ~:300) e `read GIT_CONFIG_VALUE_0 <<< /tmp/vazio` (redireciona os hooks). Com `GIT_CONFIG_COUNT=0` o `core.hooksPath` some e o pre-commit/pre-push não roda.
## O que construir (CollieCore, puro)
- A regra embutida `block` (a mesma da hb2) passa a cobrir **qualquer forma de escrever** numa variável protegida (`GIT_CONFIG*`, `GIT_DIR`, `GIT_WORK_TREE`, `GIT_EXEC_PATH`, `GIT_INDEX_FILE`, `GIT_OBJECT_DIRECTORY`): `read` (com ou sem `-r`), `printf -v`, `let`, `mapfile`/`readarray`, `getopts`, `for VAR in`, `select VAR in`, `(( VAR=… ))`, `declare -n`/`nameref`, `export -n`, `declare +x`.
- `exec -c` e `exec -a nome` seguido de `git`: tratar como `envCleared` / avaliar o comando que segue.
- `env -S` e `--split-string` avaliam a cadeia como um comando.
## Critérios de aceite (testes em `HarnessEnvFormsTests`, ≥ 10)
- Cada uma das 6 formas do problema: block (direto, dentro de `sh -c`, depois de `&&`).
- `mapfile`, `getopts`, `select`, `(( ))`, `declare -n` sobre variável protegida: block.
- As mesmas formas sobre variável comum (`read LINE`, `for f in *`, `printf -v x 1`, `let n=1`): allow.
- `exec -c ls` e `env -S 'FOO=1 ls'`: allow; `exec -c git commit`: block.
- `HarnessEnvAliasTests` e `HarnessMatcherTests` continuam passando.
## Resultado
(o laço preenche)
