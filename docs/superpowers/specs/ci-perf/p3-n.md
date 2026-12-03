# p3-1 a p3-5: tirar o relogio real de um arquivo de teste por fatia

Decisao do dono (2026-12-03): P3, tirar o relogio real dos testes. Ordem e mecanismo vem do inventario da p3-0 (`docs/ci-clock-inventory.md`, `## Resultado` de `p3-0.md`). **Cada tarefa mexe em um arquivo** (e nos fakes/fixtures que so ele usa); confira cada nome no codigo antes de mexer.

| tarefa | arquivo | hoje (sleep/poll/timelimit/date = total) | alvo do total | mecanismo sugerido (p3-0) |
|---|---|---|---|---|
| p3-1 | `Tests/CollieDaemonKitTests/DesignCommandTests.swift` | 3/4/5/0 = 12 | <= 3 | sleeps de status/join viram esperar a condicao por continuacao/stream do servidor fake; `.timeLimit` cai onde nao houver mais espera |
| p3-2 | `Tests/CollieDaemonKitTests/AskTests.swift` | 10/34/0/0 = 44 | <= 11 | `waitFor` de `askBusy`/`scrollbackText` viram esperar o evento do fake (mudanca de ocupacao, scrollback) |
| p3-3 | `Tests/CollieDaemonKitTests/AutoLandTests.swift` | 0/5/2/3 = 10 | <= 2 | `Date().addingTimeInterval`/`hoursAgo` viram relogio injetado; `waitFor` de `appCards`/`loop.endedAt` viram continuacao no fim do laco |
| p3-4 | `Tests/CollieDaemonKitTests/WorkLoopReviewTests.swift` | 6/1/8/0 = 15 | <= 4 | revisores que dormem e lacos de `kill`/`descendants` viram o relogio do `WorkLoop` (R2) + continuacao do fake na saida do processo |
| p3-5 | `Tests/CollieDaemonKitTests/ApprovalTests.swift` | 11/31/0/0 = 42 | <= 10 | `waitFor` de `GOT:`/aprovacoes viram stream do fake do terminal; sleeps "para nao chegar nada" viram avancar o `TestClock` do arquivo |

Regras: o teste continua provando **o mesmo comportamento** (nao apague afirmacoes, nao troque um teste por outro mais fraco; um teste que so existia para medir o relogio pode sair, com a razao no `## Resultado`). Um seam novo de producao (relogio injetavel, gancho de evento) e aceito se for pequeno, com valor padrao igual ao de hoje, sem mudar comportamento. A catraca (`scripts/ci/lint.sh`, gate do laco) **falha quando a contagem cai abaixo do baseline**: depois de converter, rode `scripts/ci/lint.sh --update-baseline` e commite `scripts/ci/test-time-baseline.txt` (so as linhas do seu arquivo devem mudar; confira no diff). Nao commite `docs/ci-clock-inventory.md` (o check regera o inventario so para medir; o Pastor o regera depois que as cinco entrarem). As tarefas rodam uma de cada vez.

Sem relogio real nem sleep novo; so `swift test --filter` por nome, **sem** a suite inteira nem `SandboxGrantTests`/`SandboxProfileTests`. Check: `scripts/check-ci-perf.sh p3-N` (nao o altere): confere o total do arquivo no inventario regerado <= alvo e roda as suites do arquivo **duas vezes**. Cada tarefa escreve o resultado em `docs/superpowers/specs/ci-perf/p3-N-resultado.md` (um arquivo por tarefa, para os merges em paralelo nao colidirem); nao edite este arquivo.

## Criterios de aceite (por tarefa)
- Total do arquivo no `docs/ci-clock-inventory.md` regerado <= alvo da tabela.
- As suites do arquivo passam duas vezes seguidas pelo `--filter`; o tempo delas cai ou fica igual (registre antes/depois no `## Resultado`).
- `scripts/ci/lint.sh` e `scripts/ci/check-architecture.sh` passam; nenhum `Task.sleep`/`waitFor(`/`.timeLimit`/`addingTimeInterval` novo em lugar nenhum.

## Resultado
Em `p3-1-resultado.md` ... `p3-5-resultado.md`.

## Achado do revisor (p3-1, tentativa 3 recusada)
`DesignCommandTests.twoCallersHaveSeparateUndo` (~:1001): depois do undo de W, o teste tem de continuar conferindo a **visao de M** (FromM presente e FromW ausente no documento lido por M), nao so a copia local de W. Espere o sync por evento do fake; se nao houver evento, mantenha ali o unico `waitFor` restante (o alvo <= 3 comporta). Nao enfraqueca outra afirmacao para compensar.
