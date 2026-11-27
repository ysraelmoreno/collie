# hc7: menores da `rev-h2` (falha do socket, timeout do commit, cwd do Cursor)

Onda h3 (achados da revisão `rev-h2` da onda h2; leia `docs/superpowers/specs/harness/design.md`, `harness2/hb1`–`hb6.md` e `harness3/rev-h2.md`). Sem relógio real nem sleep; só `swift test --filter`. Código em `Sources/CollieCore/HarnessMatcher.swift`, `HarnessLexer.swift` e `Sources/CollieDaemonKit/Harness*.swift`. Check: `scripts/check-harness3.sh hc7` (não o altere). Não escreva a spec nem o check; o laço preenche só `## Resultado`.

## O problema
- **m1:** o fail-closed do cliente (`HarnessHookClient.noAnswer`) só vale para timeout. Daemon fora ou erro de socket vira `allow`. Uma harness que entrou depois do lançamento do terminal fica 5 s sem fail-closed, e o `ask` morre em 5 s e vira `allow` até o terminal ser relançado.
- **m2:** `isAtLeastAsStrict` compara `run` e `mode` do `commit`, mas não o `timeout`: um afrouxamento por timeout é adotado sozinho.
- **m3:** o Cursor: `claudePayload` só passa `command`, não o `cwd`/`working_directory` do Shell; um caminho relativo depois de um `cd` persistente do Cursor é resolvido a partir do root.
- **m4:** o payload perto de 1 MiB é escapado na `Request`; se o socket tiver limite de quadro menor, o erro não é timeout e vira `allow`.
- **m5:** `harness.adopt` num commit sem harness apaga o pin sem aviso.
## O que construir
- Erro de socket (conexão recusada, EOF, quadro grande) com a harness ativa: o mesmo fail-closed do timeout (`deny`/`ask` conforme o `mode`), com a mensagem "a harness não respondeu". Sem harness ativa, `allow`.
- `isAtLeastAsStrict` passa a comparar também o `timeout` do `commit` (menor ou igual é mais estrito).
- O `PreToolUse` do Cursor passa o `cwd` do payload para o matcher quando existe.
- Medir o limite de quadro da `Request` e, acima dele, tratar como o payload grande da hb4 (recusa com a mensagem do limite).
- `harness.adopt` sem harness no commit-base: recusa com a mensagem "o commit não tem harness; use `--clear` para apagar o pin" (nova flag explícita, só admin).
## Critérios de aceite (testes em `HarnessMinors3Tests`, ≥ 10)
- Socket recusado, EOF e quadro grande com harness ativa e `mode: block`: deny; em `ask`: ask; sem harness: allow.
- `commit.timeout` maior que o do pin: recusa; menor ou igual: adota.
- Cursor com `cwd` no payload: caminho relativo protegido é resolvido a partir do `cwd`.
- `adopt` sem harness no commit: recusa; com `--clear`: apaga o pin (admin).
- `HarnessPinTests`, `HarnessClaudeHookTests`, `HarnessCursorHookTests` e `HarnessCommandTests` continuam passando.
## Resultado
(o laço preenche)
