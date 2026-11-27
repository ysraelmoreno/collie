# hb6: os menores da revisão `rev-h` (m1, m2, m3, m4, m5, m6, m7, m8)

Onda h2 (achados da revisão `rev-h` da onda h; leia `docs/superpowers/specs/harness/design.md`, `h1`–`h6.md` e `spike-report.md`). Sem relógio real nem sleep; só `swift test --filter`. Código em `Sources/CollieCore/HarnessMatcher.swift`, `HarnessLexer.swift` e `Sources/CollieDaemonKit/Harness*.swift`. Check: `scripts/check-harness2.sh hb6` (não o altere).

## O que construir
- **m1:** o `PreToolUse` tem timeout de 5 s e o `ask` espera 60 s: o hook morre antes e vira `allow`. O timeout do `PreToolUse` em `AgentLaunch` (Claude) e no plugin do Cursor vira **65 s** quando há regra `ask`, 5 s caso contrário; e o hook que não obtém resposta do daemon no prazo responde `deny` (não `allow`) quando há regra `block` carregada na sessão.
- **m2:** fail-closed estreito: uma palavra dinâmica só dispara o fail-closed quando é a **palavra de comando**, ou a de subcomando de um comando coberto por regra; `"$EDITOR" f`, `$HOME/bin/x` e `case … esac` comuns não viram "bloqueado como 'git push*'"; a mensagem do fail-closed diz o motivo real ("comando não analisável").
- **m3:** um laço rodando libera só os **terminais que o laço roda** (o de cada tentativa e as lanes), não todos os do cercado: o Shepherd, os workers do `summon` e os terminais humanos continuam sob a harness. (Confira em `harnessLoopRunning`.)
- **m4:** textos: `harnessDoctor`, `HarnessGitHooks` e `work.config` dizem que o `--no-verify` é recusado no `PreToolUse` do **Claude e do Cursor** (o matcher é o mesmo); o `work.config` deixa de dizer que os hooks "vêm depois".
- **m5:** o matcher do `PreToolUse` inclui `NotebookEdit` (campo `notebook_path`) em `protect`.
- **m6:** `harnessSessions` (ler, `await`, gravar) não perde atualização com `PreToolUse` em paralelo na mesma sessão: a leitura-modificação-escrita é síncrona, sem `await` no meio.
- **m7:** o contador de follow-ups do Cursor zera ao começar uma sessão nova no mesmo terminal; `cursorStop` também cobre o turno digitado direto pelo usuário (ocioso), não só o de um ask.
- **m8:** `collie harness doctor` acusa quando a pasta de hooks é gravável pelo mesmo usuário fora do perfil do sandbox (teste de escrita) e a doc diz que o 0555 só segura sob o sandbox; o `pre-push` casa `git push <remote> <refspec>` e `requireBefore` por refspec bate.
## Critérios de aceite (testes em `HarnessMinorsTests`, ≥ 10)
- Um teste por item: timeout 65 com `ask`; `"$EDITOR" f` allow e comando dinâmico em posição de comando block; laço libera só os terminais do laço; textos; `NotebookEdit` em protect; duas chamadas paralelas na mesma sessão sem perda; contador do Cursor zera; doctor acusa pasta gravável; refspec.
- `HarnessPinTests`, `HarnessWrapperTests`, `HarnessClaudeHookTests`, `HarnessCursorHookTests` e `HarnessGitHooksTests` continuam passando.
## Resultado
(o laço preenche)
