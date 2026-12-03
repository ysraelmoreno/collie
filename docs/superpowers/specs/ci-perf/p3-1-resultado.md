# p3-1: sem relogio real em DesignCommandTests — Resultado

Spec: `p3-n.md` (incluindo o achado do revisor da tentativa 3). Memoria usada: `14F44930` (plano P3 em fatias, alvo por arquivo), `8714C2CE` (fatias em serie). Reusa o `ChangePulse`/`onChange` da p3-2 e p3-5.

## Mecanismo

- Seam pequeno de producao, sem mudar comportamento: `DesignService.changed` (um `ChangePulse`) dispara quando o pool de clientes muda (slot criado/removido, cliente ligado, slot tomado/liberado); mais `busyClients` (leitura). Nenhum sleep, relogio ou laco novo em `Sources/`.
- `idleClientCloses`: `waitFor(10)` -> `onChange(d.router.design.changed) { liveClients == 0 }` (limitado a 30 s pelo `onChange`: uma regressao falha com mensagem, nao trava).
- `maxEightClients`: `Task.sleep(800 ms)` "ate os oito ficarem ocupados" -> `onChange { busyClients == 8 }`. Mesma afirmacao depois ("design engine busy").
- Motor real: a sincronizacao do collab entre processos nao tem evento (o figcraft so responde `collab.peers`; conferido em `crates/engine/src/live.rs`). Ficaram polls, um por teste:
  - `twoCallersHaveSeparateUndo`: um unico `waitFor` le a visao de **M** nas duas fases: primeiro M ve o no de W (`design.inspect node: theirs`), entao W faz o undo, e a mesma espera exige no documento lido por M `FromM` presente e `FromW` ausente. As duas afirmacoes originais continuam (mais `sawTheirs` e o `ok` do undo, com mensagem). Atende o achado do revisor: nada lido so da copia de W.
  - `realEngineHTMLArtifact`: o laco `for 0..<20 + Task.sleep(500 ms)` vira um `waitFor` com a mesma condicao (`stale`) e o historico `seen` na mensagem.
  - `designPanelJoinsWithoutClick`: o `waitFor(15)` do observador e o laco com `Task.sleep(200 ms)` viram um `waitFor`: a primeira resposta viva do observador e a base, entao o painel e mostrado e a mesma espera exige um peer a mais. Afirmacoes: observador vivo e painel entrou.
- `.timeLimit(.minutes(3))` saiu dos cinco testes do motor real (decisao do laco autonomo): cada `await` que sobrou tem prazo proprio (socket 60/120 s, comandos MCP com timeout, `waitFor` com prazo), entao uma regressao falha em vez de travar.
- Nenhuma afirmacao removida ou enfraquecida; nenhum teste trocado.

## Contagem (inventario regerado)

| | sleep | poll | timelimit | date | total |
|---|---|---|---|---|---|
| antes | 3 | 4 | 5 | 0 | 12 |
| depois | 0 | 3 | 0 | 0 | **3** (alvo <= 3) |

## Tempo (`swift test --filter DesignCommandTests`, mesma maquina, 122 testes em 4 suites)

| | suite DesignCommandTests | so os 5 testes mudados (soma) |
|---|---|---|
| antes (bbcc23e4) | 188,2 s | 9,36 s |
| depois | 190,1 s | 9,15 s |

A diferenca da suite (2 s) e ruido de carga: os testes mudados ficaram iguais ou mais rapidos (`idleClientCloses` 0,94 -> 1,04; `maxEightClients` 3,70 -> 3,70; `realEngineHTMLArtifact` 1,74 -> 1,47; `twoCallersHaveSeparateUndo` 0,93 -> 0,99; `designPanelJoinsWithoutClick` 2,05 -> 1,96). O ganho maior e na CI: sem relogio, a carga do runner nao vira falha.

`scripts/check-ci-perf.sh p3-1`: passou (suites duas vezes). `lint.sh` e `check-architecture.sh`: passaram. Baseline: so as linhas de `DesignCommandTests.swift` mudaram (sleep e timelimit sairam, poll 4 -> 3).
