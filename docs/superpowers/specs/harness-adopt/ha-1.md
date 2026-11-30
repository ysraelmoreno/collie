# ha-1: `collie harness adopt` nunca funciona: o CLI nao anexa o token de admin a esse comando

Achado (2026-11-30): o dono rodou `collie harness adopt --terminal <id>` num Terminal.app comum (fora de um terminal do Collie) e recebeu `Invalid admin token`. O app tambem nao tem botao para o paddock base, e **nao ha nenhuma chamada a `harness.adopt` em `Sources/CollieApp`**. Resultado: **nao existe caminho para o dono adotar uma harness mais frouxa** (a base dele, do commit 0617c978, fica ignorada: "a harness do HEAD e mais frouxa que a em vigor; ignorada (so o dono troca a base: harness.adopt)").

Sem relogio real nem sleep; so `swift test --filter` por nome. **Nao rode `SandboxGrantTests` nem a suite inteira.** Check: `scripts/check-harness-adopt.sh ha-1` (nao o altere). O laco preenche so `## Resultado`. Confira a causa no codigo citado; se nao se confirmar, pare e escreva em `## Resultado` o que viu.

## A causa
`Sources/collie/CLI.swift`, `send(_:_:)` (~:60-77): o CLI so le o arquivo `admin.token` e o anexa quando `command.hasPrefix("admin.")`, `"ui."`, `"android."`, `"design.engine."`, ou `command == "factory.bait.run"`, ou (`paddock.`/`memory.`/`work.`/`lot.`/`plugin.` sem `COLLIE_TOKEN`). **`harness.adopt` nao esta na lista**: o CLI o manda sem token e o daemon (`CommandRouter.swift` ~:498, `if req.command == "harness.adopt" { try await adminOnly(req, peer: peer) ... }`) responde `Invalid admin token`. O daemon ja faz o resto certo (so o dono, nunca um terminal). Dentro de um terminal do Collie o CLI ja recusa o token de admin (`the admin token can't be used from inside a Collie terminal`).

## O que construir
- Uma **funcao pura e testavel** `AdminRouting.usesAdminToken(_ command: String, hasTerminalToken: Bool) -> Bool`, a **lista unica** dos comandos que pedem o token de admin, e o `send` passa a chama-la. Coloque-a no alvo de biblioteca que o CLI ja usa (`CollieClient` ou `CollieCore`) se o executavel `collie` nao tiver alvo de teste, sem mudar o comportamento atual. Acrescente `harness.adopt`. Confira os **outros** comandos que o `CommandRouter` roteia por `adminOnly` e ainda nao estao na lista (`rtk proxy grep -n "adminOnly" Sources/CollieDaemonKit/CommandRouter.swift`): cada um que o dono deve poder rodar pelo CLI entra; cada um que e so do app fica de fora, listado no teste com o motivo.
- O resto **nao muda**: dentro de um terminal (`COLLIE_TERMINAL_ID` presente) o CLI continua recusando o token de admin; o token de admin nunca vai para um comando de agente; `harness.adopt` continua `exposedToMCP: false` e continua exigindo `adminOnly` no daemon (nenhuma mudanca no roteador).
- Documentacao: `docs/referencia.md` (secao da harness) diz como adotar: `collie harness adopt --paddock <id>` / `--terminal <id>` / `--bay <id>` num shell **fora do Collie**, e que a nova base e a do HEAD commitado, mesmo mais frouxa. A mensagem de `HarnessInitCLI.swift` ~:37 ("rode `harness adopt` no app") passa a dizer "rode `collie harness adopt` num shell fora do Collie".

## Criterios de aceite (suite `AdminRoutingTests`, pelo menos 8 testes)
- `usesAdminToken`: `harness.adopt` sem token de terminal = true; `admin.comments`, `ui.snapshot`, `android.status`, `design.engine.status`, `factory.bait.run` = true; `paddock.list` sem token = true e com token = false; `memory.search` com token = false; `ask` (comando de agente) = false; `harness.explain` = false.
- **Cobertura da lista:** um teste le o `CommandRouter.swift` por `#filePath` e confere que todo `req.command == "<nome>"` roteado por `adminOnly` esta em `usesAdminToken` (true) ou numa lista `appOnly` do proprio teste com o motivo; um comando admin novo sem entrada no CLI quebra o teste (o caso do `harness.adopt`).
- Ponta a ponta com um daemon de teste (`withDaemon`): `harness.adopt` com o token de admin do daemon de teste e o `terminal` de um terminal sem baia adota a base (responde `linha de base da harness: a de <sha>`); sem token responde `Invalid admin token`; com o token de um terminal tambem recusa.
- `scripts/ci/lint.sh` e `scripts/ci/check-architecture.sh` passam; nenhum `Task.sleep`/`waitFor(` novo (a catraca de testes barra).

## Resultado
(o laco preenche)
