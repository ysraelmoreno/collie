# p3-4: sem relogio real em WorkLoopReviewTests — Resultado

Spec: `p3-n.md`. Memoria usada: `14F44930` (plano P3 em fatias, alvo por arquivo). Reusa o `onChange(d.changed)` da p3-2 (`p3-2-resultado.md`) e o `bounded` de `RouterTests.swift`.

## Mecanismo

Sem seam novo de producao: so `WorkLoopReviewTests.swift` mudou.

- `scratchFoldersGoOnCancel` e `cancelMidReviewWritesNoRefusal`: os 4 revisores que dormiam 3600 s viram `parkedUntilCancel()` (helper privado do arquivo): esperam num `AsyncStream` que ninguem alimenta e saem so com o cancelamento da task, como o turno cortado pelo cancel do laco. O relogio do `WorkLoop` (R2, sugerido pela p3-0) nao foi preciso: o teste prova o cancelamento, nao um prazo. Decisao do laco autonomo.
- `routerNeverCountsABusyReviewer`: `waitFor(20)` do badge `working` vira `onChange(d.changed)` (mudanca real de badge dispara o pulso).
- `reapKillsDescendantsOutsideTheGroup`: o shell imprime o pid do filho (`echo $!`) assim que o cria; o teste le essa linha em vez de varrer a tabela de processos a cada 10 ms, e ainda afirma que `WorkLoop.descendants` o acha. A saida do filho vira `DispatchSource.makeProcessSource(.exit)` (kqueue NOTE_EXIT), armado com o filho vivo antes do `reap`. Ambas as esperas sob `bounded(30)`, so para transformar travamento em falha.
- `.timeLimit` caiu de 5 testes sem espera de relogio restante (`routerNeverCountsABusyReviewer`, `reviewerSummonFailingAfterTheLaunchLeavesNothing`, `daemonStartRemovesAnOrphanReviewer`, `reapSparesTheGroupOfALeaderThatLeft`, `reapKillsDescendantsOutsideTheGroup`). Ficaram 3 guardas contra travamento: `leftoverProcessOfTheJudgedAgentIsKilledBeforeTheReviewers` (bloqueia em `waitpid` de um `sleep 600`) e os dois de cancelamento (esperam o trinco `reviewerAsked`).
- Nenhuma afirmacao removida ou enfraquecida (a de `descendants` ficou explicita).

## Contagem (inventario regerado)

| | sleep | poll | timelimit | date | total |
|---|---|---|---|---|---|
| antes | 6 | 1 | 8 | 0 | 15 |
| depois | 0 | 0 | 3 | 0 | **3** (alvo <= 4) |

## Tempo (`swift test --filter WorkLoopReviewTests`, 77 testes, mesma maquina)

| | total |
|---|---|
| antes (d677cea4) | 16,69 s |
| depois | 16,84 s |

Igual (ruido): o tempo e o dos lacos falsos e do git. `reapKillsDescendantsOutsideTheGroup` leva 0,35 s.

`scripts/check-ci-perf.sh p3-4`: passou (suite duas vezes). `lint.sh` e `check-architecture.sh`: passaram. Baseline: so as tres linhas de `WorkLoopReviewTests.swift` mudaram (sleep e poll sairam, timelimit 8 -> 3).
