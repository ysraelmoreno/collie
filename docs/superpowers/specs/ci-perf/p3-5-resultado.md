# p3-5: sem relogio real em ApprovalTests — Resultado

Spec: `p3-n.md`. Memoria usada: `14F44930` (plano P3 em fatias, alvo por arquivo), `512B4305` (aprovacao por opcao: o chat nunca digita num dialogo; e o que os testes de "nada digitado" provam). Reusa o `onChange(d.changed)` da p3-2 (`p3-2-resultado.md`).

## Mecanismo

- Seam pequeno de producao, sem mudar comportamento: o `ChangePulse` existente (`AskCoordinator.changed`) agora tambem dispara
  - a cada evento do `ApprovalTracker` (`raised`/`updated`/`cleared`), em `AskCoordinator.attach`: uma aprovacao restaurada ou levantada no fim da janela de entrada vem de um timer, sem saida no terminal, entao o pulso de saida nao a via;
  - a cada linha do chat (`post` em `WorkChatCommands.swift`), mesmo sem painel `work` aberto.
- `ApprovalTests.swift`: os 31 `waitFor` (incluindo o do helper `pending` e o do `typed`) viram `onChange(d.changed)`.
- Sleeps que sairam (decisao do laco autonomo):
  - `hookMarksPending` (2 x 300 ms): `work.hook` so responde depois de `hookPermission` rodar (sincrono, sob o lock do tracker); o estado lido depois da resposta e final.
  - `approveStaleSendsNothing` (segundo trecho, 500 ms) e `terminalsCannotApprove` (300 ms): o silencio vira barreira — o teste digita `z` como o usuario (`typed`) e exige `GOT:z`: se o daemon tivesse digitado algo antes, a proxima linha lida pelo script seria a dele. Prova mais que o silencio de antes. As afirmacoes de estado (pendente, nenhum `GOT:`) foram para antes da barreira.
  - `dialogRightAfterInput` (500 ms): o `KEYS:31/1b` final ja prova que nada chegou ao dialogo entre as duas aprovacoes (mesmo argumento que `injectWaitsForTheWindowScan` ja usava sem sleep); a leitura de bytes logo apos a recusa ficou.
- Ficaram 6 sleeps: esperam janelas reais do `AskCoordinator`/`Fanout` (prontidao do terminal, janela de eco do prompt, `answerReaction`, `inputQuiet`) para provar que nada chega depois delas. O `TestClock` do arquivo move so o `ApprovalTracker` dos `Rig`; tira-los pede relogio injetavel no coordenador e nos timers do `Fanout` (fatia propria).
- Nenhuma afirmacao removida ou enfraquecida.

## Contagem (inventario regerado)

| | sleep | poll | timelimit | date | total |
|---|---|---|---|---|---|
| antes | 11 | 31 | 0 | 0 | 42 |
| depois | 6 | 0 | 0 | 0 | **6** (alvo <= 10) |

## Tempo (`swift test --filter ApprovalTests --filter ApprovalTrackerTests`, mesma maquina)

| | total |
|---|---|
| antes (bc0a9e87) | 40,25 s |
| depois | 38,13 s |

`scripts/check-ci-perf.sh p3-5`: passou (suites duas vezes). `lint.sh` e `check-architecture.sh`: passaram. Baseline: so as linhas de `ApprovalTests.swift` mudaram (poll saiu, sleep 11 -> 6).
