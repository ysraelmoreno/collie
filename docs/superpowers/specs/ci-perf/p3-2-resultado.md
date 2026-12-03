# p3-2: sem relogio real em AskTests — Resultado

Spec: `p3-n.md`. Memoria usada: `14F44930` (plano P3 em fatias), `8713184F` (relogio real curto quebra na CI), `4977E312` (filtro `AskTests` casa `RemoteAskTests`; o check usa as suites do arquivo).

## Mecanismo

- Seam de producao pequeno: `ChangePulse` (em `AskCoordinator.swift`), `AskCoordinator.changed`. Dispara a cada mudanca de `targets`/`waiters` do coordenador, a cada saida de terminal anexado (depois do append no scrollback), a cada mudanca real de badge (`StreamHub.badges`) e a cada escrita do `AskInbox` (o roteador passa `asks.changed`). Sem assinante custa um lock; nao muda comportamento. `Daemon.changed` expoe para os testes.
- `AskTests.swift`: helper `onChange(pulse) { cond }` re-checa a condicao a cada pulso (assina antes da primeira leitura); `bounded(30, ...)` (ja existente em `RouterTests.swift`) so transforma um travamento em falha.
  - 31 `waitFor` de `askBusy`/`scrollbackText`/`badge`/inbox/`askResult` → `onChange(d.changed)`.
  - `hookWatcher` (sleep 30 ms em laco) → le o scrollback a cada pulso; avisa o pulso depois de contar um hook (`Delivered`).
  - `inFlight` e o laco de `queued(b)` (testes so do coordenador) → `onChange(asks.changed)`.
- Nenhuma afirmacao removida ou enfraquecida.

## Contagem (inventario regerado)

| | sleep | poll | timelimit | date | total |
|---|---|---|---|---|---|
| antes | 10 | 34 | 0 | 0 | 44 |
| depois | 7 | 2 | 0 | 0 | **9** (alvo <= 11) |

Ficaram (decisao do laco autonomo, sem dono para perguntar):
- 5 sleeps "para nao chegar nada" (`noWaitDeliversReplyToAsker` 500 ms, `noWaitReadBeforeQuietTypesNoNotice` 4 s, `noWaitShellAskerNotTyped` e `noWaitHeldUntilApprovalResolved` 1,5 x `replyQuiet`, `noWaitNotTypedIntoPlainCustom` 1 s): provam ausencia depois da janela de silencio do `replyQuiet`, que ainda e relogio real do coordenador. Tirar pede relogio injetavel no `AskCoordinator` (fatia propria).
- `writeStallDoesNotBlockOtherAsks` 100 ms: deixa a escrita de X travar antes da sonda; sem ele o teste prova menos.
- `fileHookWatcher` 30 ms: le um arquivo escrito por processo de fora (sem evento do daemon).
- 2 `waitFor`: o log de eventos de memoria (`flush` + leitura, fora do pulso) e o arquivo de saida do Cursor custom (escrito pelo `cat` filho).

## Tempo (`swift test --filter` das 4 suites do arquivo, mesma maquina)

| | total | Shift | Delivery | Reply | NoWait | Soak |
|---|---|---|---|---|---|---|
| antes (HEAD~1) | 29,98 s | 29,98 | 23,29 | 17,27 | 16,52 | 7,50 |
| depois | 29,95 s | 29,94 | 23,19 | 17,34 | 16,36 | 7,27 |

Igual: o tempo de parede e o da trilha `Shift`, feito de turnos do agente falso e janelas de idle (nao de esperas do teste). O ganho e de robustez: nenhuma espera depende mais de um tique de 50 ms sob carga.

`scripts/check-ci-perf.sh p3-2`: passou (suites duas vezes). Baseline: so as duas linhas de `AskTests.swift` mudaram.
