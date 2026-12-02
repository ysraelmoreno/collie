# hb1: o agente não afrouxa a própria regra (B1 da revisão `rev-h`)

> **Substituída pela ha-2/ha-3** (`docs/superpowers/specs/harness-adopt/`): a harness vale pelo commit no HEAD do worktree; `harness adopt`, `HarnessPin` e `harness-pins/` foram removidos. O texto abaixo é histórico.

Onda h2 (achados da revisão `rev-h` da onda h; leia `docs/superpowers/specs/harness/design.md`, `h1`–`h6.md` e `spike-report.md`). Sem relógio real nem sleep; só `swift test --filter`. Código em `Sources/CollieCore/HarnessMatcher.swift`, `HarnessLexer.swift` e `Sources/CollieDaemonKit/Harness*.swift`. Check: `scripts/check-harness2.sh hb1` (não o altere).

## O problema (bloqueador)
`HarnessHookCommand.harnessLoaded` lê a harness no HEAD a cada chamada e `HarnessHook.resolve` troca `session.config` por qualquer `.file`, inclusive `.file(nil)`. Quem move o HEAD é o agente: `git switch --orphan x`, `git switch --detach <commit sem harness>`, `git revert --no-edit <commit que pôs a harness>`, `git checkout HEAD~3 -- collie-work.json`, ou commitar um `collie-work.json` ilegível, e tudo vira `allow` (inclusive nos git hooks). Contradiz o `design.md`: "o agente não afrouxa a regra na mesma sessão".

## O que construir
- **Linha de base por cercado**, guardada pelo daemon **fora do worktree** (na pasta de estado do daemon, por `paddockId`): a primeira config legível lida do cercado, com o hash do commit de onde veio. Ela só muda por **adoção** (item abaixo).
- **Config efetiva = a linha de base**, nunca "o que o HEAD diz agora". Uma leitura do HEAD que seja **igual ou mais estrita** que a base (todas as regras da base presentes, cada uma com modo igual ou mais severo, nenhuma regra embutida a menos, `protect` e `deny` superconjunto) é adotada automaticamente; uma leitura **mais frouxa** (regra removida, modo rebaixado, `harness` ausente, `.file(nil)`, arquivo ilegível, HEAD sem commit) **não vale**: a base continua e um aviso curto ("a harness do HEAD é mais frouxa que a em vigor; ignorada") entra no contexto, no `harness explain` e no `work config`.
- **Adoção de afrouxamento só pelo dono**: um comando admin `harness.adopt` (só do app, como os outros comandos admin; token de terminal não o aciona) troca a base pelo HEAD atual. Sem comando de agente que altere a harness.
- `collie-work.json` e `.collie/**` entram no `protect` **por padrão** (regra embutida, fora do arquivo), em Edit/Write/Bash.
- Sessões novas e terminais convocados (`summon`) leem a **mesma base do cercado** (um agente não afrouxa commitando e convocando um worker).
- Sem base ainda (primeira leitura do cercado) e sem harness no HEAD: `allow`, como hoje; a primeira config legível vira a base.
## Critérios de aceite (testes em `HarnessPinTests`, ≥ 10)
- Base com `deny "git push*"` em block; HEAD passa a ter harness ausente / `.file(nil)` / arquivo ilegível / modo `advisory` / regra removida: a efetiva continua a base, `git push` segue recusado, aviso presente.
- `git switch --orphan`, `git revert` do commit da harness e `git checkout HEAD~3 -- collie-work.json` (simulados pela mudança do HEAD no fake): nada afrouxa.
- HEAD mais estrito (regra nova, modo subiu): adotado.
- `harness.adopt` pelo canal admin troca a base; pelo canal de terminal recusa.
- Edit/Write/Bash em `collie-work.json` recusados por padrão.
- Um worker convocado lê a mesma base.
- `HarnessClaudeHookTests`, `HarnessCursorHookTests`, `HarnessGitHooksTests` e `HarnessCommandTests` continuam passando.
## Resultado
(o laço preenche)
