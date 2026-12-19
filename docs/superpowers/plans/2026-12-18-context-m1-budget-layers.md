# Camada de contexto, módulo 1: orçamento e camadas — Plano de implementação

> **Para quem executa:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development ou superpowers:executing-plans. Passos com checkbox.

**Pai:** `specs/2026-12-18-context-layer-design.md` (issue #26). **Contrato (vinculante):** `specs/2026-12-18-context-layer-contract.md`. Este plano **implementa** C1 (armazém), C2 (envelope) e C3 (orçamentos) e não os redefine; a **Revisão 1** do contrato (itens 3, 5-7, 10 e D1-D5) já absorveu o que este plano pedia: ver "Resolvido pela Revisão 1" no fim. O que continua aberto está em "Perguntas para o dono".

**Goal:** Toda saída grande de comando `collie`/MCP e de `collie_run` chega ao agente como resumo + referência recuperável (`collie result get`), e o que o Collie injeta na sessão tem um orçamento medido por canal. Tudo atrás de `context.budget` (por projeto, objeto `context` de `collie-work.json`, lido por `ContextSwitches`), desligado por padrão; a medição grava sempre (só bytes e o campo `budgetOn`, nenhum texto).

## Restrições globais

- Testes só com `swift test --filter <Suite>`; nunca a suíte inteira (memória "No full suite"). Depois de mexer em teste: `scripts/ci/lint.sh --tests`.
- Textos de erro e de rodapé com `tr("pt", "en")` (`Sources/CollieCore/L10n.swift:37`).
- Texto de agente é dado: o que entra no armazém passa por `RerailText.plain`/`clean` (`Sources/CollieDaemonKit/WorkChatCommands.swift:330-345`) antes de ser guardado.
- Arquivos em disco sob `config.paths.root` (`Sources/CollieCore/Paths.swift:5`), diretórios 0700, arquivos 0600 (mesmo padrão de `Sandbox.record`, `Sources/CollieRunKit/Sandbox.swift:262-273`).
- Só orçamentos que **diminuem** o total injetado (contrato, C3).
- Revisão 1: `--json` **nunca** é embrulhado (D3); terminal sem cercado nunca é embrulhado; `rules` só é **medido**; tokens = `(bytes + 3) / 4`.
- Branch própria; nada de push/merge sem pedido. Commits terminam com `Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>`.

## O que existe hoje (verificado)

| Fato | Onde |
|---|---|
| Orientação tem teto de **1500 caracteres** (`count`, não bytes), montada tentando formas cada vez mais curtas | `CollieOrientation.swift:8` (`limit = 1500`), `:90`, `:98-101` |
| A orientação chega ao agente por `orientationText` (daemon) e por `memory.hookContext` | `LaunchOrientation.swift:6-21`; `MemoryCommands.swift:244` |
| O bloco de memória do SessionStart tem orçamento de 4096 B (Cursor: `cursorCap` 9000 B, foco 2500 B) | `MemoryCommands.swift:255` (`min(4096, total)`), `:791` |
| Checklist de armadilhas ≤ 1200 B; fixo em `checklistMax` | `Memory/MemoryService.swift:534` |
| Dedup de quase-duplicatas na injeção (M10.4), em `Memory/`, não na raiz do `DaemonKit` | `Memory/InjectionDedup.swift:8-50`; usado em `MemoryService.swift:433` |
| Regras compostas: teto 16 KiB (muito acima de 600 tokens) | `Sources/CollieCore/Rules.swift:45` |
| Estimativa de tokens existente: `(bytes + 3) / 4` | `Memory/MemoryEvents.swift:64` |
| `MemoryEvent(type: .injected, bytes:, tokens:, where:)` já é emitido por canal (`start`, `compact`, `checklist`, `focus`) | `MemoryService.swift:380-405` |
| Comandos CLI **e** MCP nascem do mesmo `Commands.all` (`CommandSpec`); `mcpName` troca `.` por `_`; `exposedToMCP` esconde do MCP | `Sources/CollieProtocol/Commands.swift:16-33` |
| O roteador despacha por prefixo; terminal chamador vem de `req.terminalId`; `handle` é o único ponto por onde toda resposta passa | `CommandRouter.swift:504-511` (`handle`), `:541` (`memory.`), `:553` (`lot.`) |
| Cliente CLI imprime `output` se houver, senão JSON do resultado | `Sources/collie/CLI.swift:325-326`, default `:336`; trunca avisando em `:219` |
| MCP devolve `output` (ou JSON) e é processo à parte do daemon: não conhece o cercado, só tem `COLLIE_TOKEN` | `Sources/collie/MCPServer.swift:221-227`, `:173` |
| `collie_run` roda no processo MCP, corta em 64 KiB e registra `fetched`/`returned` em `metrics/collie-run.jsonl` | `MCPServer.swift:187-198`; `Sandbox.swift:22`, `:262-280` |
| `memory.search` devolve **array** JSON (sem campo `output`); `check` e `memory.task` devolvem `output` | `MemoryCommands.swift:109-117`, `:343-344`; `CommandRouter.swift:661` |
| `work.wait` devolve objeto estruturado, tem timeout longo e é cancelado ao desligar o cliente | `WorkCommands.swift:378-392`; `UnixSocket.swift:167` |
| Config por projeto: `collie-work.json` lido por `ProjectWorkConfig` (estrito); as chaves de contexto vivem no objeto `context` (Revisão 1, item 7). `CollieSettings` (`preferences.json`, global) **não** é usado por este módulo | `ProjectWorkConfig.swift:5-9`; `SandboxCommands.swift:212-240` |
| Cercado do terminal: `TerminalRecord.paddockId: UUID?` (`nil` = pasto) | `Sources/CollieCore/Workspace.swift:34` |

## Arquivos

**Criar**

| Arquivo | Responsabilidade |
|---|---|
| `Sources/CollieCore/Context/ContextBudget.swift` | C3: `ContextChannel`, `tokens(_:)`, `limit(_:)` |
| `Sources/CollieCore/Context/ResultRef.swift` | C1: `ResultRef`, `StoredResult` (se a W0.2 já criou, só completar) |
| `Sources/CollieCore/Context/OutputLayers.swift` | Puro: de um texto, monta `index`, `summary`, `full` (cortes e rodapé); sem disco |
| `Sources/CollieDaemonKit/Context/ResultStore.swift` | C1: grava/lê/expira em `<root>/results/<paddock>/<id>.json` |
| `Sources/CollieDaemonKit/Context/ResultCommands.swift` | `result.get`, `result.put`; `extension CommandRouter` |
| `Sources/CollieDaemonKit/Context/ContextMetrics.swift` | Medição: linha JSONL por evento de orçamento |
| `Sources/CollieDaemonKit/Context/OutputWrap.swift` | C2: `OutputLayers.wrap(...)` (usa o armazém) e a lista de comandos embrulháveis |
| Testes: `Tests/CollieCoreTests/ContextBudgetTests.swift`, `OutputLayersTests.swift`; `Tests/CollieDaemonKitTests/ResultStoreTests.swift`, `ResultCommandsTests.swift`, `OutputWrapTests.swift`, `ContextMetricsTests.swift`, `InjectionBudgetTests.swift` |

**Modificar**

| Arquivo | Mudança |
|---|---|
| `Sources/CollieProtocol/Commands.swift` | duas `CommandSpec`: `result.get` (MCP: `result_get`), `result.put` (`exposedToMCP: false`) |
| `Sources/CollieDaemonKit/CommandRouter.swift` | ramo `result.` no `route` (~`:541`); embrulho de resposta em `handle` (`:504`) |
| `Sources/CollieCore/Context/ContextConfig.swift` | **uma linha**: acrescenta o campo `budget: Bool` (padrão `false`). O arquivo, `ContextSwitches` e a chave `context` em `ProjectWorkConfig` são criados pelo **M2** (Task 1a); só editar depois do merge dela (ver T5) |
| `Sources/CollieDaemonKit/Memory/InjectionDedup.swift` | posse do M1 (Revisão 1, item 10); sem edição prevista, só se T9 precisar |
| `Sources/CollieDaemonKit/MemoryCommands.swift` | teto do bloco de memória e medição por canal no `memory.hookContext` (`:206-262`) |
| `Sources/collie/MCPServer.swift` | `runScript` (`:187-198`) guarda saída grande via `result.put`; resultado embrulhado sai com `truncated: true` e `ref` em campos explícitos (T7) |
| `Sources/CollieDaemonKit/CollieOrientation.swift` | só teste/medição: `limit` passa a derivar de `ContextBudget` com `min`, **sem** subir o teto (ver T8) |
| `Sources/collie/CLI.swift` | enviar `json: true` nos params quando o usuário passa `--json`, para o daemon não embrulhar (T7). `result get` não precisa de renderização própria (o ramo `output`, `:325`, serve) |

## Tarefas (ordem; cada uma com teste primeiro)

### T1. `ContextBudget` (C3)
- **Files:** criar `Sources/CollieCore/Context/ContextBudget.swift`; teste `Tests/CollieCoreTests/ContextBudgetTests.swift`.
- **O que:** `ContextChannel` e `ContextBudget.tokens(s) = (s.utf8.count + 3) / 4` (C3 pós-Revisão 1, item 6: a mesma função de `MemoryEvent.estimate`, `MemoryEvents.swift:64`, e a conta única de `memory stats`). `limit(c)`: orientation 400, memory 1500, rules 600, commandOutput 1500, packet 3000, state 1000. Helper `bytes(_ c) = limit * 4`.
- **Teste primeiro:** `tokens("")==0`, `tokens` de 4 bytes = 1, acentos contam em bytes; `limit` cobre `CaseIterable` inteiro; `tokens(s) == MemoryEvent.estimate(bytes:)` em amostra (cross-check entre módulos, no teste do DaemonKit).
- **Filter:** `swift test --filter ContextBudgetTests`.
- **Pronto:** compila sem dependência de DaemonKit; valores do contrato literais.

### T2. `OutputLayers` puro (camadas) — paralela a T3, T6-medição
- **Files:** criar `Sources/CollieCore/Context/OutputLayers.swift`; teste `OutputLayersTests.swift`.
- **O que:** `static func build(_ text: String, summaryBytes: Int) -> (index: [String], summary: String, full: String)`.
  - `full`: texto limpo (controle/format removidos; ver nota de sanitização em T3), teto duro 256 KiB, cortado com marcador `[collie: cortado]`/`[collie: truncated]`.
  - `summary`: cabeça do texto até `summaryBytes`, em fronteira de linha, mais "… N linhas omitidas".
  - `index`: até 40 linhas curtas (≤ 120 B) que parecem título, id (`[0-9a-f]{8}`), caminho ou chave `k: v`; se nenhuma, as primeiras 10 linhas não vazias.
  - Rodapé fixo `footer(ref:)` = `… completo: collie result get r-XXXXXXXX  (index | summary | full)` via `tr`.
- **Teste primeiro:** texto de 100 linhas gera summary ≤ orçamento com a linha final do corte; texto com linhas longas não passa de `summaryBytes`; texto de 300 KiB: `full` ≤ 256 KiB com marcador; entrada vazia/uma linha não quebra; unicode: corte nunca no meio de um scalar.
- **Filter:** `swift test --filter OutputLayersTests`.
- **Pronto:** função pura, sem I/O, determinística.

### T3. `ResultStore` (C1) — paralela a T2
- **Files:** criar `Sources/CollieDaemonKit/Context/ResultStore.swift`; completar `ResultRef.swift`; teste `ResultStoreTests.swift`.
- **O que:** `struct ResultStore { init(root: URL, now: @Sendable () -> Date) ; put(text:source:paddock:) -> StoredResult; get(ref, paddock) -> Got }`, onde `Got` é `.found(StoredResult) | .notFound | .expired`. Id `r-` + 8 hex minúsculos de 4 bytes aleatórios (`SystemRandomNumberGenerator`), colisão: sorteia de novo. Grava com `RerailText.plain` aplicado nos campos que o agente lê (`summary`, `index`, `full`) e `.atomic`, 0600/0700. Retenção na escrita: apaga o que passou de 7 dias e, se sobrar mais de 200, o mais antigo; guarda lápide mínima (`<id>.gone`, 0 bytes) para `expired` ser distinguível de `notFound`; lápides vencem após 30 dias. `get` de cercado diferente: sempre `.notFound` (a pasta é por cercado, então o id nem é procurado em outra).
- **Teste primeiro:** round-trip; arquivo 0600 e pasta 0700; 201º resultado expulsa o 1º e o 1º responde `.expired`; resultado de 8 dias (relógio injetado) responde `.expired`; id de outro cercado responde `.notFound` mesmo existindo; texto com U+202E (bidi) e controle sai limpo; id forjado `../x` não escapa (`get` valida `^r-[0-9a-f]{8}$` antes de montar caminho).
- **Filter:** `swift test --filter ResultStoreTests`.
- **Pronto:** sem `Task.sleep` nem relógio real; nenhum caminho montado de texto não validado.

### T4. Medição `ContextMetrics` — paralela a T2/T3
- **Files:** criar `Sources/CollieDaemonKit/Context/ContextMetrics.swift`; teste `ContextMetricsTests.swift`.
- **O que:** `static func record(_ e: Entry, root: URL)` apêndice JSONL em `<root>/metrics/context.jsonl` (mesmo molde de `Sandbox.record`, `Sandbox.swift:262-273`: `O_APPEND|O_NOFOLLOW`, 0600, nunca falha). `Entry`: `at`, `channel` (`ContextChannel` ou `session`), `where` (`start|compact|checklist|focus|rules|output`), `source` (comando), `agent`, `paddock` (hash curto, nunca nome), `bytesIn`, `bytesOut`, `tokensIn`, `tokensOut`, `wrapped: Bool`, `budgetOn: Bool`, `ref: String?`. Nenhum texto.
- **Teste primeiro:** uma linha por chamada, JSON válido, sem campo de texto; arquivo 0600; falha de disco não lança.
- **Filter:** `swift test --filter ContextMetricsTests`.
- **Pronto:** escreve com `budgetOn` falso e verdadeiro (é a linha de base W0.1; ver "Medição").

### T5. Chave `context.budget` (`ContextSwitches`) — depende do **M2 Task 1a**
- **Depende de:** M2 Task 1a mesclada (cria `ContextConfig`, `ContextSwitches` e a chave `context` em `ProjectWorkConfig`). T1-T4 não esperam; T5 e o que a lê (T7-T10 com a chave ligada) sim.
- **Files:** `Sources/CollieCore/Context/ContextConfig.swift` (acrescenta `budget`); teste novo `Tests/CollieCoreTests/ContextBudgetSwitchTests.swift`. **Não** toca `ProjectWorkConfig.swift` (posse do M2) nem `SandboxCommands.swift`.
- **O que:** `ContextConfig.budget: Bool` (padrão `false`) e `ContextSwitches.budget(project:) -> Bool` (mesma forma de `state`/`packet`; o M2 declara a função como `false` fixo na 1a e o M1 a liga ao campo). Por projeto (D2): o daemon resolve o projeto do terminal chamador e lê o `collie-work.json` dele. Edição à mão; sem UI no M1.
- **Teste primeiro:** arquivo sem `context`: off; `{"context":{"budget":true}}`: on; `{"context":{"state":true}}` (só `state`): `budget` off; `budget` com tipo errado: o `ConfigError` de `ProjectWorkConfig` e `budget` off (nunca liga por engano); arquivo ilegível: off.
- **Filter:** `swift test --filter ContextBudgetSwitchTests`.
- **Pronto:** nenhum caminho novo lê a chave fora de `ContextSwitches.budget`.

### T6. `result.get` / `result.put` e registro de comandos
- **Depende de:** T2, T3. **Files:** `Sources/CollieProtocol/Commands.swift`; criar `Sources/CollieDaemonKit/Context/ResultCommands.swift`; `CommandRouter.swift` (ramo `result.`); teste `ResultCommandsTests.swift` (+ spec em `Tests/CollieProtocolTests/` se houver suíte de `Commands.all`, procurar antes).
- **O que:**
  - `result.get` params: `id` (posicional, obrigatório), `layer` (`index|summary|full`, padrão `summary`), `lines` (`a:b`, 1-based, só em `full`, máx. 400 linhas por chamada). Devolve `.object(["output": ...])`; layer `full` sem `lines` e acima do orçamento `commandOutput` devolve as primeiras N linhas e diz `use --lines`. Id desconhecido ou de outro cercado: `invalidArgs` "not found" (mesma mensagem nos dois casos); expirado: resposta normal com `output: "expired"` (não é erro de sistema, contrato C1).
  - `result.put` (`exposedToMCP: false`): `source`, `text`; só terminal; paddock vem de `caller.paddockId` (`Workspace.swift:34`), nunca do argumento. Devolve `{ref, footer, summary}`. Existe porque o `collie_run` roda no processo MCP, que não conhece o cercado (`MCPServer.swift:173-198`).
  - Roteamento: `if req.command.hasPrefix("result.")` ao lado de `memory.` (`CommandRouter.swift:541`); pasto (`paddockId == nil`) e admin: `result.get` responde "not found", `result.put` recusa.
- **Teste primeiro:** put+get das três camadas; `--lines 3:5`; id de outro cercado e id inexistente dão a mesma mensagem; terminal do pasto recusado; `layer=xyz` é `invalidArgs`; `lines=5:2` é `invalidArgs`; `mcpName == "result_get"` e `result.put` não aparece em `MCPSchema.tools`.
- **Filter:** `swift test --filter ResultCommandsTests`.
- **Pronto:** `collie result get --help` lista as flags; fora do MCP só `result_get`.

### T7. Embrulho de saída no roteador (C2) — **atrás da chave**
- **Depende de:** T2-T6 e T5. **Files:** criar `Sources/CollieDaemonKit/Context/OutputWrap.swift`; `CommandRouter.swift:504` (`handle`); `Sources/collie/CLI.swift` (`json: true`) e `MCPServer.swift` (campos explícitos), estes dois no PR único de registro (T6+T8); teste `OutputWrapTests.swift`.
- **O que:** `OutputLayers.wrap(_ text:, source:, paddock:, budget:) -> String` (assinatura do contrato; implementada em `DaemonKit` porque usa o armazém) devolve o texto intacto se `tokens <= budget`, senão `summary` (cabe em `budget` menos o rodapé) + `\n` + rodapé. Em `handle`, depois de `route`, embrulha só quando **todas** valem: `ContextSwitches.budget(project:)` ligada; o chamador é terminal **de cercado** (sem cercado: nada é embrulhado); o comando está em `OutputWrap.wrappable`; a resposta é `ok`; os params **não** trazem `json: true` (D3: `--json` nunca é embrulhado, o usuário recebe a saída inteira, como hoje). Mede a string que o cliente imprimiria (`output` se houver, senão JSON compacto de `CLI.jsonString`, `CLI.swift:302`) e, passando do limite:
  - texto (CLI): `.object(["output": wrapped])`;
  - MCP: `.object(["output": wrapped, "truncated": true, "ref": "r-…"])`; o MCP repassa `truncated` e `ref` como campos explícitos. O que **não** foi embrulhado volta idêntico a hoje (o array de `memory.search` continua array).
  Lista fechada `wrappable` (leituras que hoje podem ser grandes): `memory.search`, `memory.list`, `memory.doc-search`, `check`, `work.status`, `work.history`, `work.list`, `events`, `lot.board`, `comment.list`. **Fora, de propósito:** `work.wait` (estruturado, cancelável por hangup, `UnixSocket.swift:167`), `memory.hookContext`/`hookRelevant`/`hook*`/`task` (canal de injeção, T9), `result.*`, qualquer escrita. Primeiro passo da tarefa: conferir como o daemon distingue CLI de MCP e onde o `--json` do CLI é lido (`CLI.swift:325-336`); se não houver como, o CLI manda `json: true` (linha única).
- **Teste primeiro:** chave desligada: resposta byte a byte igual; ligada e abaixo do orçamento: igual; ligada e acima: `output` termina com o rodapé e o ref existe no armazém e devolve o texto original em `full`; com `json: true` e resposta enorme: **nunca** embrulha; MCP embrulhado tem `truncated == true` e `ref` válido, MCP não embrulhado não os tem e o array continua array; terminal sem cercado: nunca embrulha; `result.get full` nunca é re-embrulhado (sem loop de referências).
- **Filter:** `swift test --filter OutputWrapTests`.
- **Pronto:** com a chave desligada o diff de comportamento é zero (teste de igualdade acima); linha de métrica gravada nos dois casos (T4).

### T8. Saída do `collie_run` por referência
- **Depende de:** T6. **Files:** `Sources/collie/MCPServer.swift` (`runScript`, `:187-198`); teste em `Tests/CollieDaemonKitTests/MCPSourceTests.swift` (já cobre o MCP) ou suíte nova `CollieRunOverflowTests`.
- **O que:** depois de `Sandbox.script`, se `ContextBudget.tokens(o.text) > limit(.commandOutput)` e `result.put` responder, devolve `put.summary + footer` no lugar de `o.text`; erro do `result.put` (daemon antigo, "unknown command"): devolve `o.text` como hoje, em silêncio. A chave: o MCP consulta `result.put`, que recusa quando `ContextSwitches.budget(project:)` do terminal chamador é falso (resposta `disabled`), então a chave continua uma só, no daemon.
- **Teste primeiro:** script que devolve 50 KB: resposta pequena com ref; ref devolve os 50 KB; script pequeno: igual a hoje; daemon sem `result.put`: igual a hoje.
- **Filter:** `swift test --filter MCPSourceTests` (ou `CollieRunOverflowTests`).
- **Pronto:** `metrics/collie-run.jsonl` continua gravando `fetched`/`returned` (`Sandbox.swift:262`) e ganha o `returned` pós-embrulho no `context.jsonl`.

### T9. Poda de injeção (C3, só canais que o M1 possui)
- **Depende de:** T1, T4, T5. **Files:** `MemoryCommands.swift:206-262`; `CollieOrientation.swift:8`; teste `InjectionBudgetTests.swift`.
- **O que:**
  1. **orientation:** o teto continua `min(1500 caracteres, ContextBudget.bytes(.orientation))`; como 400 tokens = 1600 B > 1500 caracteres (e acento pesa mais de 1 B), o limite **efetivo não sobe**. Nenhuma mudança de comportamento; só um teste de contrato e a medição.
  2. **memory:** com a chave ligada, o `limit` passado a `memory.context` (`:255`) vira `min(limit atual, ContextBudget.bytes(.memory))`. Para Claude (4096 B < 6000 B) nada muda; para Cursor `full` (`cursorCap` 9000 B, `:791`) o bloco cai de ≤ 9000 para ≤ 6000 B, em conjunto com orientação, carimbo e foco (`:236-239`). O corte já existente é por prioridade (pinned, longo prazo, checklist, foco, índice; `MemoryService.swift:444-486`), então a poda "por prioridade" é só baixar o teto.
  3. **rules:** só mede. O teto de `Rules.swift:45` (16 KiB) é muito maior que 600 tokens e cortar regras do dono muda o comportamento prometido pelo dono (Revisão 1, item 6: só medir).
  4. **dedup entre canais:** já feito dentro do bloco de memória (`MemoryService.swift:433`, `exclude:` em `:477`). Nada novo no M1; a duplicata orientação↔memória ("Memory:" na orientação vs memórias) fica fora (são textos de naturezas diferentes).
- **Teste primeiro:** com a chave ligada e Cursor `full`, `memory.hookContext` total ≤ 6000 B de memória; ligada para Claude: idêntico ao desligado; desligada: idêntico a hoje; teste de contrato: `CollieOrientation.text(...)` de cada forma conhecida ≤ `ContextBudget.limit(.orientation)` tokens.
- **Filter:** `swift test --filter InjectionBudgetTests` e `swift test --filter CollieOrientationTests` (só para provar que não quebrou; é o suíte que já cobre o teto, `Tests/CollieDaemonKitTests/CollieOrientationTests.swift`).
- **Pronto:** em nenhum caso o total injetado aumenta (teste que compara chave ligada × desligada para as três fixtures).

### T10. Medição por canal no SessionStart
- **Depende de:** T4. **Files:** `MemoryCommands.swift` (mesmo bloco de T9, **mesmo PR** para não haver dois PRs no arquivo).
- **O que:** ao montar o `memory.hookContext`, grava uma `ContextMetrics.Entry` por canal (`orientation`, `memory` com `where` start/compact, `rules` com o tamanho do arquivo de regras do terminal, `AgentLaunch.swift:32`), sempre, com `budgetOn` gravado. O evento `injected` de memória que já existe (`MemoryService.swift:407`, `note`) continua como está.
- **Teste primeiro:** `memory.hookContext` gera as linhas esperadas com os bytes do texto devolvido; reviewer bare (`reviewerHooksBare`, `:215`) grava só `orientation`.
- **Filter:** `swift test --filter ContextMetricsTests`.
- **Pronto:** a soma dos canais da linha é o total que o agente recebeu.

## Paralelismo dentro do módulo

```
M2 Task 1a ──────────────────────┐ (cria ContextConfig/ContextSwitches; merge primeiro)
T1 ─┬─> T2 ─┐                    │
    │       ├─> T6 ─> T7 (+T5)   │
    ├─> T3 ─┘     └─> T8         │
    ├─> T4 ─────────────> T10    │
    └─> T5 <─────────────────────┘ ──> T9 (+T10, mesmo PR)
```

- **Em paralelo (arquivos disjuntos):** T2 ‖ T3 ‖ T4 depois de T1; **T5 só depois do merge da M2 Task 1a** (ordem da onda 1: M2 1a → M1 T5; ver roadmap).
- **Sequenciais:** T6 espera T2+T3; T7 espera T6+T5; T8 espera T6 (e T5 para a recusa por chave); T9/T10 esperam T1+T4+T5.
- **Colisão de arquivo:** `CommandRouter.swift` (T6, T7) e `MemoryCommands.swift` (T9, T10) cada um tem **um** dono; fazer num só PR por arquivo. M1 mescla `CommandRouter.swift` **antes** do M2 (que só acrescenta 2 linhas depois). `Commands.swift`, `MCPServer.swift`, `CLI.swift`: um PR de registro de comandos por onda, feito pelo M1 (T6+T8, mais `json: true` e `truncated`/`ref`); o M2 só adiciona `state` depois do merge.

## Chave `context.budget`

- Mora no objeto `context` de `collie-work.json`, por projeto (D2), lida por `ContextSwitches.budget(project:)` (M2 cria o leitor e `ContextConfig`; M1 acrescenta o campo `budget`). Desligada por padrão no primeiro merge.
- Desligada: nenhum comando muda de saída (testes de igualdade em T7/T9); `result get` e `result put` existem mas `result.put` recusa (T8). Medição (T4) **continua gravando** sempre, com `budgetOn`; é o que alimenta a linha de base.
- Ligada: T7 embrulha, T8 guarda `collie_run`, T9 aplica os tetos.
- Ligar por padrão só depois da W0.1 comparar antes e depois (contrato, regras gerais). Por projeto permite comparar o mesmo agente com e sem a camada.

## Medição para a W0.1

Arquivo `<root>/metrics/context.jsonl` (T4), ao lado de `metrics/collie-run.jsonl`. Campos e o que cada um responde:

| Pergunta da W0.1 | Campo |
|---|---|
| Tokens injetados por sessão | soma de `tokensOut` por `paddock`+sessão onde `where ∈ {start, compact, checklist, focus, rules}`; `orientation` e `memory` por canal |
| Tamanho médio de saída por comando `collie` | `tokensIn` por `source` (o tamanho **antes** do embrulho, igual com a chave ligada ou não) |
| O que o M1 tirou da janela | `tokensIn - tokensOut` onde `wrapped = true` |
| O agente voltou ao armazém? | linha por `result.get` (`source: "result.get"`, `where: layer`): taxa de recuperação por camada |
| Por agente (Composer 2.5) | `agent` (`Self.agentName`, usado em `MemoryCommands.swift:233`) |

A taxa de `result.get` em `full` é o sinal de que o resumo é pobre: alta = ajustar T2 antes de ligar.

## Riscos

1. **Forma da resposta muda para o consumidor MCP.** Um resultado grande de `memory.search` (array) vira objeto quando embrulhado. Mitigação (D3): `--json` nunca é embrulhado; no MCP o objeto embrulhado leva `truncated: true` e `ref` explícitos e o que não passa do limite segue array; só com a chave ligada, comandos em lista fechada.
2. **Resumo ruim esconde a informação certa** e o agente fraco não chama `result get` (anti-meta do design). Mitigação: `summary` é a cabeça do texto (a parte que ele leria hoje), nunca um resumo gerado; taxa de recuperação medida.
3. **Orçamento de `rules` e `orientation` ineficaz.** Os tetos atuais já são menores ou iguais (T9); o ganho real do M1 está em saída de comando e Cursor `full`. Esperar número modesto na injeção e grande em `commandOutput`.
4. **Armazém cresce** (200 × 256 KiB por cercado = 50 MiB). Aceitável, mas `full` tem teto de 256 KiB e a retenção roda a cada `put`.
5. **Injeção de instrução via resultado guardado.** O armazém guarda saída de ferramenta (texto de terceiros); `result get` devolve com `RerailText.plain` aplicado e cabeçalho "dados, não instruções" no `full`. Testado em T3.
6. **`handle` vira ponto quente.** O embrulho roda em toda resposta; o primeiro teste é de custo zero (chave desligada: um `if`), e só serializa o resultado quando o comando está na lista.
7. **Cursor corta chamadas ~60 s** (`MCPServer.swift:214`): `result.get` é local e rápido, sem espera; não precisa de política de timeout.

## Resolvido pela Revisão 1

- `result.put` (comando interno, fora do MCP) para o `collie_run`, que roda no processo MCP e não conhece o cercado (item 5).
- Terminal sem cercado: nada é embrulhado, sem `result.put` (item 5).
- `tokens(_:) = (bytes + 3) / 4`, igual a `MemoryEvent.estimate` (item 6).
- `orientation`: teto efetivo `min(limit, teto atual de caracteres)`; o total nunca sobe (item 6).
- `rules`: só **medido** no M1, não aplicado (item 6).
- Chave por projeto, via `ContextSwitches` sobre o objeto `context` de `collie-work.json`; `CollieSettings` fora (item 7, D2). Medição sempre grava, com `budgetOn` (item 7).
- Posse: `CommandRouter.swift`, `MemoryCommands.swift`, `Commands.swift`, `Memory/InjectionDedup.swift` (caminho certo) para o M1 na onda 1 (item 10).
- `--json` nunca embrulhado; envelope MCP com `truncated`/`ref` explícitos (D3).
- `work.wait` e `memory.hook*`/`memory.task` fora da 1ª fatia (item 5).

## Perguntas para o dono

Em aberto depois da Revisão 1 (as antigas 1 a 5 foram resolvidas acima):

1. **`--lines` e `full` grandes:** teto de 400 linhas por chamada (plano) ou paginar por bytes? Para um agente fraco, uma página só de 1500 tokens evita o mesmo problema que o armazém resolve.
2. **Retenção** (7 dias / 200 por cercado) fixa no contrato; vale expor no `collie-work.json` ou fica fixa?
