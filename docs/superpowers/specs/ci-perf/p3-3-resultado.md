# p3-3: sem relogio real em AutoLandTests — Resultado

Spec: `p3-n.md`. Memoria usada: `14F44930` (plano P3 em fatias, alvo por arquivo). Seguiu o mecanismo da p3-2 (`p3-2-resultado.md`: `ChangePulse` + `onChange`).

## Mecanismo

- Seams de producao pequenos, padrao igual ao de hoje:
  - `StreamHub.emit` dispara `asks.changed` (o `ChangePulse` da p3-2). Todo evento do hub passa a acordar quem espera: card de aprovacao (`.appCard`), escrita de work (`workChanged` -> `.work`), aviso. Sem assinante custa um lock.
  - `CommandRouter.loopNow` (`{ Date() }`): o relogio do `approvedAt` de um laco na fila (as duas escritas em `WorkLoopCommands`). Os testes fixam o instante (`setLoopNow`, extensao de teste ja existente no arquivo).
- `AutoLandTests.swift`:
  - `pastLands`: `now - h * 3600` sobre o relogio falso do host (`r.host.now()`), sem `addingTimeInterval`.
  - `workStopTakesAQueuedWorkOutOfTheQueueAndWorkRunPutsItBack`: `approved >= before - 1 s` vira `approved == at` (relogio injetado; mais forte).
  - `theCardsAnswerIsTheQueuedWorksApproval`: relogio em t0 no `work run`, t0 + 60 s antes da resposta do card; afirma `approvedAt == t0 + 60 s` (prova que e o instante da resposta, nao o do run, como o `>= asked` provava). `waitFor` de `appCards`/`approvedAt` -> `onChange(d.changed)`.
  - `theDailyCapCountsTheLandsOfRealWorkRuns`: `waitFor` do card e o par `endedAt`/`loopContexts.isEmpty` -> `onChange(d.changed)` (um so, no fim do laco: o `loopEnded` ainda injeta o aviso depois de liberar o cercado, o que dispara o pulso).
- `onChange` (de `AskTests.swift`) perdeu o `private` para ser reusado; nada mais mudou la.
- Ficaram os 2 `.timeLimit` (o do `aWorkStopCancelsTheLandsCi`, ja por evento, e o da suite `AutoLandTestsHandler`): sao guardas contra travamento, sem espera de relogio; o total cabe no alvo. Decisao do laco autonomo.
- Nenhuma afirmacao removida ou enfraquecida.

## Contagem (inventario regerado)

| | sleep | poll | timelimit | date | total |
|---|---|---|---|---|---|
| antes | 0 | 5 | 2 | 3 | 10 |
| depois | 0 | 0 | 2 | 0 | **2** (alvo <= 2) |

## Tempo (`swift test --filter AutoLandTests`, mesma maquina; casa as 4 suites `*AutoLand*`)

| | total | Handler | AutoLand | Chain | Field |
|---|---|---|---|---|---|
| antes (b449bf3d) | 23,69 s | 12,31 | 14,34 | 16,79 | 23,69 |
| depois | 24,04 s | 12,61 | 14,73 | 16,64 | 24,04 |

Igual (ruido): o tempo e o dos lacos falsos e do git, nao das esperas. O ganho e robustez: nenhuma espera depende de tique de relogio sob carga.

`scripts/check-ci-perf.sh p3-3`: passou (suites duas vezes). `lint.sh` e `check-architecture.sh`: passaram. Baseline: so as duas linhas de `AutoLandTests.swift` sairam.
