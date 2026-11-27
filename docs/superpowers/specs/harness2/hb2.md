# hb2: o env apagado e o alias de git não contornam as regras embutidas (M1, M2)

Onda h2 (achados da revisão `rev-h` da onda h; leia `docs/superpowers/specs/harness/design.md`, `h1`–`h6.md` e `spike-report.md`). Sem relógio real nem sleep; só `swift test --filter`. Código em `Sources/CollieCore/HarnessMatcher.swift`, `HarnessLexer.swift` e `Sources/CollieDaemonKit/Harness*.swift`. Check: `scripts/check-harness2.sh hb2` (não o altere).

## O problema
A h5 entrega o `core.hooksPath` só por env (`GIT_CONFIG_*`). `unset GIT_CONFIG_COUNT; git commit`, `env -u GIT_CONFIG_COUNT git commit` (o `-u` é pulado em `resolve`) e `env -i PATH=/usr/bin git commit` dão `allow`. Alias: `git -c alias.c='commit --no-verify' c -m x` e `git config alias.c 'commit --no-verify'` dão `allow` (`hooksKey` ignora `alias.*`).

## O que construir (CollieCore, puro)
- Regra embutida `block` (a mesma família das embutidas da h2) para: `unset` de qualquer `GIT_CONFIG*`/`GIT_DIR`/`GIT_WORK_TREE`/`GIT_EXEC_PATH`; `env -u NOME` e `env --unset=NOME` dessas variáveis; `env -i` e `env --ignore-environment` quando o comando que segue é `git`; `export -n` dessas variáveis; `declare +x`/`typeset +x` delas.
- Regra embutida `block` para **definir um alias de git** (`git -c alias.*=…`, `git config [--global|--local|--file f] alias.*`, `git config --add alias.*`) e para **usar** `-c`/`config` com valor que contenha `--no-verify` ou `core.hooksPath`. O dev não as desliga.
- `HarnessMatcher.analyze` passa a **entender `env` com todas as opções** (`-u`, `-i`, `-S`/`--split-string`, `-C`, `--chdir`, `NOME=valor`) e a avaliar o comando que segue.
## Critérios de aceite (testes em `HarnessEnvAliasTests`, ≥ 9)
- As 3 formas de apagar o env e `export -n`/`unset`: block (direto, dentro de `sh -c`, depois de `&&`).
- Alias por `-c` e por `git config` (3 escopos): block. `git config user.name x` e `git -c color.ui=never status`: allow.
- `env FOO=1 git status` e `env -u PATH ls`: allow (só as variáveis de git contam).
- `HarnessMatcherTests` continua passando.
## Resultado
(o laço preenche)
