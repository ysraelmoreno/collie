# hb4: o `deny` não se contorna com wrappers e payload grande vira recusa (M6, M7)

Onda h2 (achados da revisão `rev-h` da onda h; leia `docs/superpowers/specs/harness/design.md`, `h1`–`h6.md` e `spike-report.md`). Sem relógio real nem sleep; só `swift test --filter`. Código em `Sources/CollieCore/HarnessMatcher.swift`, `HarnessLexer.swift` e `Sources/CollieDaemonKit/Harness*.swift`. Check: `scripts/check-harness2.sh hb4` (não o altere).

## O problema
Com `deny "git push*"` em block, dão `allow`: `arch -arm64 git push`, `xcrun git push`, `caffeinate git push`, `script -q /dev/null git push`, `trap 'git push' EXIT`, `coproc git push`, `bash <(echo git push)`, `bash /dev/stdin <<< 'git push'`, `source /dev/stdin <<< 'git push'`, `env -S'git push'` e `env --split-string='git push'`. Fora do git, com `deny "npm publish*"`: `x=publish; npm $x` e `npm --loglevel warn publish`. Payload acima de 64 KiB (`HookCommands.swift`, `claude-pretool`/`cursor-pretool`) vira `allow` em silêncio: um `Write` de 70 KB em `scripts/ci/x.sh` ou um heredoc grande passa sem matcher.

## O que construir
- `HarnessMatcher.wrappers` ganha `arch`, `xcrun`, `caffeinate`, `script`, `nice`, `nohup`, `timeout`, `stdbuf`, `exec`, `builtin`, `setsid`, `ionice`, `chroot`, `sandbox-exec`, e o parser lê as opções com valor de cada um. `env -S`/`--split-string[=]` (colado ou separado) é analisado como comando. `trap '<cmd>' SIG`, `coproc <cmd>`, substituição de processo `<(…)`/`>(…)`, `bash|sh|zsh /dev/stdin` e `source|. /dev/stdin` com here-string/heredoc tratam o texto como comando (analisado recursivamente, `maxDepth` respeitado).
- **Opções entre o comando e o subcomando:** `npm --loglevel warn publish`, `git -c k=v push` etc.: o casador pula opções conhecidas com valor (lista por ferramenta: `npm`, `yarn`, `pnpm`, `pip`, `docker`, `gh`, `kubectl`, `swift`, `xcodebuild`, `cargo`, `gradle`/`gradlew`); opção desconhecida **não** reordena: o casamento tenta com e sem pular.
- **Palavra dinâmica:** em `npm $x` ou `$cmd push`, a palavra dinâmica casa como **curinga** com a regra; uma regra `block` cujo prefixo literal casa com as demais palavras bate.
- **Payload grande:** o limite de leitura sobe para 1 MiB; acima disso, `claude-pretool`/`cursor-pretool` respondem `deny` (Bash sempre; Write/Edit quando há `protect` ou `deny` configurado e a decisão por `file_path` não puder ser tomada) com a mensagem "payload grande demais para a harness"; para Write/Edit o caminho é lido do início do JSON (`file_path`), ignorando o `content`.
## Critérios de aceite (testes em `HarnessWrapperTests`, ≥ 12)
- Cada um dos 11 exemplos do `git push` e os 2 do `npm publish`: bate com o `deny`. `echo 'git push'` e `git status`: não.
- Payload de 70 KB: Bash com `deny` configurado recusa; Write em `scripts/ci/x.sh` com protect recusa; Write benigno em `Sources/` grande (acima de 1 MiB, sem match) responde por `file_path`.
- Profundidade acima de `maxDepth`: fail-closed como hoje.
- `HarnessMatcherTests`, `HarnessClaudeHookTests` e `HarnessCursorHookTests` continuam passando.
## Resultado
(o laço preenche)
