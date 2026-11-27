# hb5: `requireBefore` enxerga o check passado e o `turnEnd` vê as edições do shell (M8, M9)

Onda h2 (achados da revisão `rev-h` da onda h; leia `docs/superpowers/specs/harness/design.md`, `h1`–`h6.md` e `spike-report.md`). Sem relógio real nem sleep; só `swift test --filter`. Código em `Sources/CollieCore/HarnessMatcher.swift`, `HarnessLexer.swift` e `Sources/CollieDaemonKit/Harness*.swift`. Check: `scripts/check-harness2.sh hb5` (não o altere).

## O problema
**M8:** no `PreToolUse`, `harnessReply` (`HarnessHookCommand.swift`) não passa `checkPassed`; o padrão é `{ _ in false }`. Com `requireBefore "git push*" → gate` o agente roda o gate e continua barrado para sempre. O teste `requireBeforeBlocksUntilTheCheckPassed` usa `passed:["gate"]`, caminho que a produção nunca percorre. **M9:** o `turnEnd` só conta arquivos de ferramentas de escrita (`PluginHooks.editedFiles`, `writeTools`, máx. 64 KiB); num turno que edita só pelo Bash (`sed -i`, codegen, `mv`) a lista fica vazia, o `Stop` libera sem rodar e o Cursor não recebe follow-up.

## O que construir
- **Evidência de check:** novo comando `harness.check <gate|smoke|área>` (CLI `collie harness check <nome>`, MCP; token de terminal): roda o check no runner do terminal (sandbox do terminal, como o `ask` check), com o `timeout` da harness, e **registra o resultado por sessão e por estado da árvore**: `{nome, passou, treeHash}`, onde `treeHash` é o hash do HEAD mais o diff do worktree (`git rev-parse HEAD` + hash de `git diff HEAD` e dos arquivos não rastreados). `requireBefore` só passa se há um registro `passou` **com o treeHash igual ao atual**; qualquer edição depois invalida. O `checkPassed` do `harnessReply` e o do git hook leem esse registro.
- A mensagem de recusa diz o comando exato: "rode `collie harness check gate`".
- **Arquivos do turno:** o `turnEnd` (Claude `Stop`, Cursor ocioso) calcula os arquivos alterados por **diff de estado** (`git status --porcelain` + hash por arquivo) entre o início do turno e o fim, não pela lista de ferramentas de escrita; a lista das ferramentas vira só dica de ordem. Limite de 500 arquivos; acima, trata como "muitos" e roda a área `smoke`.
## Critérios de aceite (testes em `HarnessCheckEvidenceTests`, ≥ 8)
- `requireBefore` sem registro: block com a mensagem do comando; `harness.check gate` passando e depois `git push` no mesmo estado: allow; editar um arquivo depois do check: block de novo; check que falhou: block.
- Registro por sessão: outro terminal não herda.
- Turno que altera arquivo só por `sed -i` (diff de estado, sem ferramenta de escrita): o `turnEnd` roda e, em `block`, o `Stop` bloqueia; no Cursor ocioso, o follow-up é entregue (máx. 3).
- Mais de 500 arquivos: roda `smoke`.
- `HarnessClaudeHookTests`, `HarnessCursorHookTests`, `HarnessGitHooksTests` e `HarnessCommandTests` continuam passando.
## Resultado
(o laço preenche)
