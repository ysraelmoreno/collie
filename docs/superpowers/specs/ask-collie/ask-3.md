# ask-3: execucao e estados da barra

Leia, nesta ordem: `../2026-12-09-ask-collie-design.md` (o desenho) e a **Task 3** de
`../../plans/2026-12-09-ask-collie-onda1.md`, com as secoes `Global Constraints` e `Review Focus` do mesmo plano.
Faca so essa tarefa. Os nomes, assinaturas e arquivos sao os do plano; confira cada nome no codigo antes de usar.
Se o plano estiver errado sobre o codigo, siga o codigo, mantenha a assinatura que as tarefas seguintes consomem e
registre a diferenca em `## Resultado`.

## Criterios de aceite
- Suite AskRunnerTests e AskBarStateTests (>= 12 testes somados); cada teste falha sem a mudanca que prova.
- Os testes que o plano lista para a tarefa existem e provam o que o nome diz.
- Sem relogio real, `sleep` nem porta fixa em teste novo; sem `Task.sleep`/`asyncAfter` novo em `Sources/`.
- Textos do app pelo `tr("pt", "en")`.
- `scripts/check-ask-collie.sh ask-3` passa; `lint.sh` e `check-architecture.sh` passam. Nao mude o script de check.

## Resultado

Feito em `26e38d75` (`feat(ask): runner and bar state`). Memória usada: `685c98ce` (o modelo só planeja, o app executa).

- `Sources/CollieCore/Ask/AskRunner.swift`: `AskStepState` e `AskRunner.run` com as assinaturas do plano. A dependência sai
  de `makes`/`needs` do catálogo: passo que precisa de uma chave feita por um passo que falhou ou foi pulado é pulado, e
  propaga o pulo. Ação fora do catálogo vira `failed`. A mensagem de erro usa `ProtocolError.message` (o `DaemonClient`
  lança `ProtocolError`, que não é `LocalizedError`), como em `BayActions.swift`.
- `Sources/CollieCore/Ask/AskBarState.swift`: fases, eventos e efeitos do plano. `submit` exige texto começando com `@`
  e manda o pedido sem o `@`. Resposta de ticket velho é ignorada. `finished` limpo → `close` + `goTo` do primeiro
  `paddock.create` (ou do `go.to`) e a barra recomeça; com `failed`/`undelivered` fica aberta, e o `esc` seguinte fecha e
  recomeça (texto vazio, `typing`).
- Testes: `AskRunnerTests` (5) e `AskBarStateTests` (12), 17 no total; os do plano mais `daemonErrorKeepsItsMessage`
  (host falso lança `ProtocolError`) e `escapeAfterAFailedFinishStartsOver` (os dois pontos da revisão da tentativa 1),
  `escapeOnThePlanGoesBackToTheText`, `planFailureKeepsTheTextAndRetries`, `cleanFinishGoesToTheGoToPaddock`.
- Decisões (laço autônomo): `edit` em `question`/`failed` só muda o texto, a mensagem continua visível até o próximo
  `submit`; `esc` em `question`/`failed` volta a `typing`; plano sem passos e sem `question` vira `failed`; `edit` e
  `submit` são ignorados em `planning`, `plan` e `running`.
- Verificação: `scripts/check-ask-collie.sh ask-3` passa (17 testes); `lint.sh` e `check-architecture.sh` passam.
