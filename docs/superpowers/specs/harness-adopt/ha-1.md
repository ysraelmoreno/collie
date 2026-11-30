# ha-1: o app nao tem como o dono adotar a base da harness (`harness.adopt` e so do app, e nenhuma tela o chama)

Achado (2026-11-30). Quando o HEAD de um paddock tem uma harness **mais frouxa** que a em vigor, a hb1 a ignora ("a harness do HEAD e mais frouxa que a em vigor; ignorada (so o dono troca a base: harness.adopt)") ate o dono rodar `harness.adopt`. Esse comando e **so do app por desenho**: `Daemon.swift` (~:238, `adminPeerCheck`) recusa o token de admin de qualquer processo que nao seja o app, em todo caminho (o CLI e um script **nao** servem, nem com o token certo: "admin commands are only accepted from the Collie app"). Mas `grep -rn "harness.adopt" Sources/CollieApp` **nao acha nada**: nenhuma tela o chama. Resultado real: o dono tentou adotar o commit 0617c978 (o `--no-raise` da hr-1) e **nao ha como**; o Stop hook reclama sem parar.

Nao mude o daemon nem o roteador: o `harness.adopt` continua `adminOnly` + app-only, `exposedToMCP: false`. Construa so a **tela** que o chama. Molde: `Sources/CollieApp/AutoPinPreferences.swift` (Preferencias > Lacos > "Aterrissagem sozinha": uma linha por paddock, `client.adminCall(...)`, estado puro separado da view). Sem relogio real nem sleep; so `swift test --filter` por nome. **Nao rode `SandboxGrantTests` nem a suite inteira.** Check: `scripts/check-harness-adopt.sh ha-1` (nao o altere). O laco preenche so `## Resultado`. Se a causa nao se confirmar, pare e escreva em `## Resultado` o que viu.

## O que construir
- `HarnessAdoptPreferences` (view) em Preferencias > Lacos, logo apos "Aterrissagem sozinha": **uma linha por paddock** (inclusive o **paddock base**, que hoje nao tem botao em lugar nenhum) com o estado e o botao **"Adotar a harness do HEAD"**.
- `HarnessAdoptFlow` **puro** (como o `AutoPinFlow`): le o estado de um paddock e monta a chamada, sem UI. Duas chamadas ao daemon, ambas ja existentes: `harness.explain` (ou o que mostra a base atual versus a do HEAD; confira `Sources/CollieDaemonKit/HarnessPin.swift` e `HarnessProtect.swift` para a leitura mais barata: a base atual, o sha do HEAD, e se o HEAD e **mais frouxo**) e `admin`-call `harness.adopt {paddock: <id>}`. Se o `harness.adopt` precisar do prefixo `admin.` no `adminCall`, siga o que o `adminCall` ja faz; **nao** renomeie o comando.
- O estado mostra, em uma linha: "base: a de <sha7>" ou "sem base fixada"; "HEAD: <sha7>"; e **um aviso explicito quando o HEAD e mais frouxo** (o que deixa de ser protegido ou bloqueado, ex.: "o HEAD deixa de proteger scripts/ci/lint-baseline.txt"), porque adotar solta uma trava. O botao so habilita com o daemon conectado e o HEAD legivel; um HEAD ilegivel ou sem harness mostra o motivo e desabilita.
- **Confirmacao antes de soltar:** se o HEAD e mais frouxo, o clique pede uma confirmacao com o texto do aviso (o botao do dialogo diz "Adotar mesmo assim"); se nao e mais frouxo, adota direto. Depois de adotar, a linha se atualiza ("base: a de <sha7 do HEAD>").
- Docs: `docs/referencia.md` (secao da harness) diz que a adocao e **so pelo app, em Preferencias > Lacos**, e que o CLI nao a faz; a mensagem de `HarnessInitCLI.swift` (~:37, "rode `harness adopt` no app") passa a dizer onde: "em Preferencias > Lacos".

## Criterios de aceite (suite `HarnessAdoptFlowTests`, pelo menos 8 testes)
- Estado: sem base fixada; base igual ao HEAD (nada a adotar, botao desabilitado); HEAD mais frouxo (aviso listando o que solta, confirmacao exigida); HEAD mais rigido (adota direto); HEAD ilegivel; HEAD sem harness; daemon desconectado (desabilita).
- A chamada: monta `harness.adopt` com o id do paddock; um erro do daemon aparece como mensagem, sem estourar; uma segunda adocao seguida e idempotente.
- O paddock base entra na lista (um teste com um paddock base e um normal: os dois tem linha).
- Nenhum teste usa `Task.sleep`/`waitFor(`/relogio real; `scripts/ci/lint.sh` e `scripts/ci/check-architecture.sh` passam.

## Resultado
(o laco preenche)
