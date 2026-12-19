# Camada de contexto, módulo 3: pacote da tarefa — plano de implementação

> **Para quem executa:** use superpowers:subagent-driven-development ou superpowers:executing-plans, tarefa a tarefa. Passos com `- [ ]`.

**Pai:** `docs/superpowers/specs/2026-12-18-context-layer-design.md` (módulo 3) · **Contrato:** `docs/superpowers/specs/2026-12-18-context-layer-contract.md` (este módulo **produz** C6 `TaskPacket`/`WorkerReport` e C7 `AttemptRecord`; **consome** C1 a C5 dos módulos 1 e 2, sem redefini-los). Onda 2: só começa depois de M1 e M2 mesclados (ou dos tipos de W0.2 mais stubs).

## Objetivo

O laço compõe, por tentativa, um prompt fresco e curto: objetivo, passo atual, memórias por **referência** (id8 + título), resultado da tentativa anterior, critério de pronto, só a fatia de arquivos da tarefa. O agente fraco não carrega histórico e não precisa lembrar de nada: o que importa chega no prompt e o detalhe fica sob demanda (`collie memory get`, `collie result get`, busca no índice único). Workers devolvem um relatório estruturado com teto; cada tentativa deixa um `AttemptRecord`. Tudo atrás de `context.packet`, desligado por padrão.

Anti-meta herdada: o pacote **não** pode injetar mais tokens que o prompt de hoje na média; a medição (tarefa 12) decide ligar.

## Como o laço monta o prompt hoje (verificado)

- O prompt de cada tentativa é `WorkLoop.prompt(task:spec:attempt:tries:dir:notes:gate:map:)` em `Sources/CollieDaemonKit/Work/WorkLoop.swift:1499` (não em `WorkLoopCommands.swift`, que só tem o adaptador `LoopHost`: `summonRequest` :1206, `summon` :1214, `ask` :1228). Chamado no efeito `.ask` em `WorkLoop.swift:663`, que lê a spec por `host.readSpec` (:661, protocolo `LoopHost` :7/:50), filtra as notas `[loop <id>]` da própria tarefa (:662) e procura o mapa de funcionalidades (:663).
- O prompt carrega: título e tentativa, regras fixas (commit antes de build, `turnRule`/`buildRule` :1493-1494), o `check` e o `gate`, o mapa, **uma linha** de memória só com comando e termos (`TaskMemoryTerms.line`, `Memory/TaskMemoryTerms.swift:33`, teto 400 B, sem texto de memória), as notas de falha (`promptNotes` :1469, teto `acceptPromptChars`) e a spec inteira (ou o título), sem teto. É o ponto de substituição.
- Notas de tentativas passadas: `[loop <id>] ...` em `Work.notes`; `WorkTask.lastFailure` (`CollieCore/Work.swift:46`) guarda a última razão; o diário `LoopEvent` (`Work.swift:168`) é um anel (comentário em :597). Não existe registro durável por tentativa: C7 é novo.
- Fim de tentativa: a máquina pura `AttemptMachine.reduce` (`Work/AttemptMachine.swift:156`) emite efeitos; `.journal(.verdict, …)` é tratado em `WorkLoop.swift:~620` e `AttemptDecision.decide` (`Work/AttemptDecision.swift:60`) dá o desfecho. Tokens da tentativa chegam em `r.tokens` e viram `e.tokens` no `agentDismissed` (:632).
- Memória por tarefa hoje: só instrução ao agente para rodar `memory search` com termos. O ranking real existe fora do laço: `ChecklistFocus.build` + `ChecklistRanking.pick` (`Memory/ChecklistRanking.swift:6,38`) para o checklist de início de sessão (`MemoryService.swift:399`), e `memory.task` (`MemoryCommands.swift:339`) que devolve o bloco de prompt sob demanda. O laço não injeta memória nenhuma por conta própria.
- RAG hoje: `memory.doc-ingest` (`DocIngest.swift:5`, chunks de 2500 caracteres sob o título) e `memory.doc-search` (`MemoryCommands.swift:135`, `MemoryIndex.searchChunks` :503, mistura palavras e vetor). Só documentos ingeridos pelo dev; nada de specs do repo, tentativas ou memórias no mesmo índice.
- Partição: `WorkTask.scope` e `needs` (`Work.swift:49`) e `TaskScheduler` (`Work/TaskScheduler.swift:15-37`) já impedem sobreposição de escopo entre tarefas simultâneas; a faixa roda numa `LaneWorktree` (`WorkLoopLanes.swift`, `LaneWorktree.swift`). O worker, porém, vê a spec inteira e a worktree inteira.
- Subagente: `summon` (`ShepherdCommands.swift:124`) sem contrato de relatório; o laço invoca `router.loopSummon` (`WorkLoopCommands.swift:850`). O retorno de um summon é texto livre via `reply`/`ask`.
- Handoff: `Handoff.text` (`Work/Handoff.swift:19`), teto 4096 B, só no fim do laço; M2 o muda para renderizar `TaskState`.

## Mudanças de contrato necessárias (a registrar no contrato antes de delegar)

1. **Colisão de nome `TaskState`.** `CollieCore/Work.swift:3` já define `public enum TaskState` (open/inProgress/done/…); C4 define `struct TaskState` e C6/C7 o usam. No mesmo módulo `CollieCore` não compila. Pedido a M2/contrato: renomear o do contrato (sugestão: `AgentState`). Este plano escreve **`<TaskStateType>`** onde cabe esse nome e usa o que o contrato fixar; a tarefa 0 aguarda isso.
2. **`MemoryRef` não existe no contrato.** C6 `compose(... memories: [MemoryRef] ...)` cita um tipo sem definição (há um `MemoryRef` aninhado em `MemoryObservability.swift:21`, outra coisa). Definir em `CollieCore/Context/TaskPacket.swift`: `struct MemoryRef { id8: String; kind: String; title: String }` (título já limpo por `RerailText.clean`, máx 160 B). Este módulo é o dono.
3. **`WorkTask` em C6** é o `CollieCore.WorkTask` (`Work.swift:37`); como o compositor mora em `CollieCore` (puro), `spec` entra como parâmetro: `compose(task:spec:...)`. A assinatura de C6 ganha `spec: String?`, `attempt: Int`, `tries: Int`, `check: String?` já está no `task`. Pedido: aceitar esta assinatura.
4. **Chave `context.packet`.** O contrato diz "HarnessConfig/config do projeto" mas `HarnessConfig` é o bloco `harness` de `collie-work.json` com campos estritos (`HarnessConfig.swift:7`). Pedido a M1 (dono do leitor de chaves): `ContextSwitches.packet(project:) -> Bool` em `CollieCore/Context/`, uma única função de leitura para as quatro chaves. M3 só chama.
5. **`WorkerReport.status`** é `String` (done|blocked|failed): preferir `enum Status: String` com os três valores, mesma codificação JSON. Compatível; só tipa melhor.
6. **C7** ganha `packet: Bool` (o desfecho veio de um prompt de pacote?) e `packetTokens: Int?`, para o painel comparar com e sem pacote. Campos opcionais, aditivos.
7. **Posse:** `WorkLoop.swift` não está na tabela de posse; é editado por M3 na onda 2 (só `prompt`/`.ask`/ponto de fim de tentativa). Incluir na tabela. `Sources/CollieProtocol/Commands.swift`, `Sources/collie/MCPServer.swift`, `CLI.swift` para `report`: já listados (M3).

## Arquivos

**Criar**
- `Sources/CollieCore/Context/TaskPacket.swift` — `TaskPacket.compose`, `MemoryRef`, corte por orçamento (puro).
- `Sources/CollieCore/Context/WorkerReport.swift` — `WorkerReport` (+ `clean`, tetos 400/200 B).
- `Sources/CollieCore/Context/AttemptRecord.swift` — `AttemptRecord` e a linha JSONL.
- `Sources/CollieDaemonKit/Context/AttemptLog.swift` — append-only `<root>/attempts/<work id>.jsonl` (0700/0600, reusa `Handoff.write` como molde :74; limite de linhas).
- `Sources/CollieDaemonKit/Context/PacketBuilder.swift` — reúne as entradas no daemon (spec, estado, memórias, tentativa anterior, fatia) e chama `TaskPacket.compose`.
- `Sources/CollieDaemonKit/Context/PacketMemories.swift` — ranqueia memórias para a tarefa (reusa `TaskMemoryTerms`, `ChecklistRanking`).
- `Sources/CollieDaemonKit/Context/UnifiedIndex.swift` — fontes extras no índice de chunks (specs, tentativas, memórias).
- `Sources/CollieDaemonKit/Context/SliceScope.swift` — fatia de arquivos e critérios do worker.
- `Sources/CollieDaemonKit/Context/ReportCommands.swift` — `report` (comando do daemon).
- Testes em `Tests/CollieCoreTests/Context/` (`TaskPacketTests`, `WorkerReportTests`, `AttemptRecordTests`) e `Tests/CollieDaemonKitTests/Context/` (`AttemptLogTests`, `PacketBuilderTests`, `PacketMemoriesTests`, `UnifiedIndexTests`, `SliceScopeTests`, `ReportCommandTests`, `LoopPacketTests`).

**Modificar**
- `Sources/CollieDaemonKit/Work/WorkLoop.swift` — `.ask` (:659-663) escolhe entre `prompt` (hoje) e `PacketBuilder`; ponto de fim de tentativa grava `AttemptRecord`. Nenhuma mudança em `prompt` (:1499): é o fallback intocado.
- `Sources/CollieDaemonKit/WorkLoopCommands.swift` — só se o host precisar de `readState`/`attemptLog` (adaptador `LoopHost`, protocolo em `WorkLoop.swift:7`).
- `Sources/CollieDaemonKit/Memory/MemoryIndex.swift` (`searchChunks` :503, `replaceChunks`) e `MemoryCommands.swift` (`memory.doc-search` :135) — fontes e filtro por `kind`; ver tarefa 7 (posse: M3 neste arquivo na onda 2; nenhum outro módulo o toca).
- `Sources/CollieProtocol/Commands.swift` (`report`, `memory.doc-search --kind`), `Sources/collie/MCPServer.swift`, `Sources/collie/CLI.swift` — registro de comandos.
- `Sources/CollieDaemonKit/ShepherdCommands.swift` (`summon`, :124) — opcional, tarefa 9: texto do contrato de relatório na orientação do worker (`CollieOrientation`, M1 é dono; ver tarefa 9).

## Chave `context.packet` e fallback

- Lida **uma vez por tentativa** em `.ask` (não por turno), por `ContextSwitches.packet(...)` (mudança 4). Desligada (padrão) ou erro de leitura: `Self.prompt(...)` exatamente como hoje, byte a byte; a suíte atual de `WorkLoopTests` precisa continuar verde sem alteração (critério de pronto de toda tarefa que toca o laço).
- Ligada mas o compositor falha (estado ilegível, orçamento zero, exceção): cai para `Self.prompt(...)` e registra uma linha de diário `context: packet recuado (<razão>)` (nota do laço, nunca falha a tentativa). Fail-open para o prompt de hoje, nunca fail-closed.
- Os efeitos da máquina (`AttemptMachine`) não mudam: o pacote só troca a string passada a `talk` (:665); retry de prompt não entregue, `nudge` e `precheckNudge` seguem iguais.
- O `check`/`gate` continuam no pacote integralmente (critério de pronto); as regras fixas (`turnRule`, `buildRule`, commit antes de build) entram como bloco curto `rules` do pacote, **dedupadas** das que `CollieOrientation` já injeta (consome o dedup de M1, `InjectionDedup`).

## Sub-fluxos paralelos dentro do módulo

Quatro fluxos que só se cruzam no compositor (tarefa 10). Cada um tem arquivos próprios.

| Fluxo | Tarefas | Arquivos exclusivos | Entrega ao compositor |
|---|---|---|---|
| A. Contrato de relatório | 1, 2, 9 | `WorkerReport`, `ReportCommands`, orientação do worker | `WorkerReport` + `report` |
| B. Partição | 3, 4 | `SliceScope`, trecho de `PacketBuilder` | `Slice {paths, spec, criteria}` |
| C. Índice unificado (RAG) | 6, 7, 8 | `UnifiedIndex`, `MemoryIndex`, `MemoryCommands` | `UnifiedIndex.search(...) -> [Hit]` |
| D. Compositor e laço | 5, 10, 11 | `TaskPacket`, `PacketBuilder`, `WorkLoop` | pacote no `.ask` |

Ordem de dependência: 0 → (A, B, C em paralelo, depois de 1 e 5 para os tipos) → 10 → 11 → 12. A tarefa 5 (tipos `TaskPacket`/`MemoryRef`/`AttemptRecord`) é o gargalo de dois minutos que destrava todos; faça primeiro.

## Tarefas

Convenção: teste primeiro, rodar com `swift test --disable-sandbox --filter <Suite>` (nunca a suíte inteira; nunca `SandboxGrantTests`/`SandboxProfileTests`); depois `scripts/ci/lint.sh --tests` e, ao criar arquivo em `Sources/`, `scripts/ci/check-architecture.sh`. Textos com `tr("pt","en")`. Sem `sleep`/relógio real nos testes novos.

### Tarefa 0 — Contrato fechado (bloqueia tudo)
- [ ] Aplicar as 7 mudanças de contrato acima ao arquivo de contrato (antes de delegar). Confirmar o nome final do struct de estado (colisão com `TaskState`) e que M1/M2 já têm `ContextBudget`, `ContextSwitches`, `ResultRef` e o struct de estado em `CollieCore/Context/` (W0.2).
- Pronto: contrato atualizado e commitado; `swift build --build-tests` compila `CollieCore` com os tipos de W0.2.

### Tarefa 1 — `WorkerReport` (fluxo A)
- Arquivos: `CollieCore/Context/WorkerReport.swift`, `Tests/CollieCoreTests/Context/WorkerReportTests.swift`.
- O quê: `WorkerReport.clean()` aplica `RerailText.clean` e os tetos (`summary` ≤ 400 B, `next` ≤ 200 B, `refs` ≤ 10, mesmas regras de corte de C4); `status` desconhecido vira `failed`; `fromOutcome(state:outcome:)` monta o relatório do daemon quando o worker não chamou `report`.
- Teste primeiro: `swift test --filter WorkerReportTests` — corta por byte sem partir UTF-8; remove escapes de terminal e injeção `[collie]`; status inválido; `fromOutcome` para done/failed/deferred.
- Pronto: Codable estável (ida e volta), nenhum campo excede o teto, o resumo nunca vazio (cai para o desfecho).

### Tarefa 2 — comando `report` (fluxo A)
- Arquivos: `DaemonKit/Context/ReportCommands.swift`, `CollieProtocol/Commands.swift`, `collie/CLI.swift`, `collie/MCPServer.swift`, `Tests/CollieDaemonKitTests/Context/ReportCommandTests.swift`.
- O quê: `collie report --status done|blocked|failed --summary … [--ref …] [--next …]`; só terminal de loop/worker, guarda por tentativa (`work` e `task` do `WorkLoop`), grava o relatório limpo em `<root>/attempts/<work id>/<task>.<n>.report.json`; um segundo `report` na mesma tentativa substitui. Não muda o estado da tarefa: "pronto" continua só por conferência (`check`), como na fábrica (plano `2026-12-17-software-factory-completa.md`, Global Constraints). `report` de outro terminal: recusa sem vazar.
- Teste primeiro: `swift test --filter ReportCommandTests` — grava limpo; segundo substitui; terminal sem laço recusa; `--summary` gigante é cortado; `status` fora da lista recusa.
- Pronto: o relatório fica lido por `PacketBuilder` na tentativa seguinte (tarefa 10) e pelo resumo final do worker.

### Tarefa 3 — `SliceScope` (fluxo B)
- Arquivos: `DaemonKit/Context/SliceScope.swift`, `Tests/CollieDaemonKitTests/Context/SliceScopeTests.swift`.
- O quê: dada uma `WorkTask` e a spec, devolve `Slice { paths: [String], spec: String, criteria: [String] }`: `paths` = `task.scope` (globs relativos, já validados por `TaskScheduler.scopeRefusal` `TaskScheduler.swift:130`); `spec` = só a seção da spec que nomeia a tarefa (cabeçalho `#` que contém o título/id; sem ele, a spec cortada em `limit(.packet)`); `criteria` = linhas de aceite/pronto da seção, mais `check`/`gate`/`accept` literais. Sem `scope`: o worker é exclusivo (`TaskScheduler.exclusive` :42), então a fatia é a spec inteira cortada, sem inventar escopo.
- Teste primeiro: `swift test --filter SliceScopeTests` — seção por cabeçalho; sem cabeçalho; tarefa sem escopo; escopo com `..` já recusado antes; spec de 5 MB vira teto.
- Pronto: determinístico; nunca devolve texto fora da spec e do escopo.

### Tarefa 4 — enforçar a fatia (fluxo B)
- Arquivos: `PacketBuilder` (bloco `slice`), `WorkLoop.swift` só para chamar.
- O quê: o pacote **diz** ao worker o escopo ("edite só: …; fora disso, não") e a lista de caminhos relevantes. A garantia forte já existe: `LaneIntegrator`/`BayPrecheck` refazem a tentativa que mexe fora do escopo? **Verificar** antes de prometer (ver Perguntas abertas); se não houver, o pacote só orienta, e o desvio de escopo vira linha no `AttemptRecord.failure`.
- Teste primeiro: `swift test --filter PacketBuilderTests` — o bloco `slice` aparece só com escopo.
- Pronto: sem prometer no texto uma proteção que o daemon não dá.

### Tarefa 5 — tipos `TaskPacket`, `MemoryRef`, `AttemptRecord` (gargalo, fluxo D)
- Arquivos: `CollieCore/Context/TaskPacket.swift`, `AttemptRecord.swift`, testes `TaskPacketTests` (só codificação/tetos) e `AttemptRecordTests`.
- O quê: tipos de C6/C7 (sem compositor ainda) com as mudanças de contrato 2, 3 e 6. `AttemptRecord.failure` cortado a 200 B e limpo.
- Teste primeiro: `swift test --filter AttemptRecordTests` — ida e volta JSON, teto de 200 B, `outcome` válido.
- Pronto: compila com M1/M2; desbloqueia as tarefas 1, 3, 6.

### Tarefa 6 — `AttemptLog` e `AttemptRecord` no laço (fluxo D/E)
- Arquivos: `DaemonKit/Context/AttemptLog.swift`, `WorkLoop.swift` (ponto do veredito), testes `AttemptLogTests`, `LoopPacketTests`.
- O quê: `AttemptLog.append(_ r: AttemptRecord, root:)`: uma linha JSON, `O_APPEND`, 0600 em dir 0700, teto de 5000 linhas por trabalho (corta as mais antigas ao passar, reescrevendo por temp+rename como `Handoff.write` :74). Chamada no fim da tentativa (depois de `decide`/`.verdict`, em `WorkLoop.swift:~620-640`) **sempre**, com ou sem `context.packet`: o registro é aditivo e o dreaming (M4) precisa dele; custo 1 linha por tentativa. `outcome`: done|failed|deferred|rotated (rotated só quando M2 rotacionar); `failure` = `RerailText.clean(reason, max:200)`; `stateRef` = caminho do estado de M2 (nil se não houver); `tokensIn` = `r.tokens` (`WorkLoop.swift:632`).
- Teste primeiro: `swift test --filter AttemptLogTests` e `swift test --filter LoopPacketTests` — append sem corromper em duas escritas seguidas; teto de linhas; arquivo 0600; um laço de teste de 2 tentativas (uma falha, uma passa) deixa 2 linhas com `outcome` certo.
- Pronto: `WorkLoopTests` existente inalterada e verde (filtro `WorkLoopTests`); nenhuma falha de escrita derruba a tentativa (`try?`, `memoryLog` como em `Handoff.swift:103`).

### Tarefa 7 — índice unificado: ingestão de fontes (fluxo C)
- Arquivos: `DaemonKit/Context/UnifiedIndex.swift`, `Memory/MemoryIndex.swift` (coluna/etiqueta `kind` nos chunks; migração aditiva), `Tests/.../UnifiedIndexTests.swift`.
- O quê: reaproveita a tabela de chunks de `memory.doc-ingest` (`DocIngest.chunk`, `MemoryIndex.replaceChunks`) e acrescenta fontes etiquetadas: `spec` (arquivos `docs/**/specs|plans/*.md` do repo, `source = "spec:<path>"`), `attempt` (uma linha por `AttemptRecord` falho: título da tarefa + `failure`, `source = "attempt:<work>/<task>/<n>"`), `memory` (título + assunto de memórias ativas, não o corpo). Reindexa por mtime; teto de chunks por fonte. Texto de tentativa passa por `RerailText.clean`; nunca inclui transcrito.
- Teste primeiro: `swift test --filter UnifiedIndexTests` — ingere spec, reindexa só o que mudou, remove a fonte sumida, tentativa falha aparece, memória arquivada não.
- Pronto: `doc-search` atual, sem `--kind`, devolve o mesmo que hoje (testes de doc existentes, verificar nome da suíte ao implementar).

### Tarefa 8 — consulta unificada e `memory doc-search --kind` (fluxo C)
- Arquivos: `UnifiedIndex.search`, `MemoryCommands.swift` (`memory.doc-search` :135), `CollieProtocol/Commands.swift` (`kind`), `CLI.swift`, `MCPServer.swift`, `UnifiedIndexTests`.
- O quê: `search(query, kinds:, limit:)` devolve hits com `source`, `heading`, **camada resumo** (primeiros 240 caracteres) e referência `source#heading` (JIT: o corpo vem por `collie memory doc-search --source X --full`); consumido pelo compositor e por `collie` sob demanda. Respeita visibilidade de cercado (`MemoryService.visible`) como o resto.
- Teste primeiro: `swift test --filter UnifiedIndexTests` — filtro por `kind`; teto de resultados; cercado alheio não vaza.
- Pronto: saída do comando cabe em `limit(.commandOutput)` (envelope de M1 cuida do resto).

### Tarefa 9 — contrato de relatório na orientação do worker (fluxo A)
- Arquivos: o texto vai no pacote (tarefa 10) **e**, para `summon` fora do laço, em `ShepherdCommands.summon` como linha opcional anexada à primeira mensagem do worker; **não** editar `CollieOrientation.swift` (posse de M1 na onda 1; M3 só pede a M1 uma linha fixa de orientação se for preciso).
- O quê: uma linha fixa "Ao terminar: `collie report --status … --summary … --ref …` (≤ 400 B); o resto, em referência." Sem hooks.
- Teste primeiro: `swift test --filter PacketBuilderTests` (a linha existe no pacote) e um teste de `summon` com o contrato (se tocar `ShepherdCommands`, filtro do suite existente de summon; descobrir o nome na hora).
- Pronto: worker sem `report` não trava nada: o daemon usa `WorkerReport.fromOutcome` (C6).

### Tarefa 10 — `TaskPacket.compose` e `PacketBuilder` (fluxo D)
- Arquivos: `TaskPacket.swift` (compose), `PacketBuilder.swift`, `PacketMemories.swift`, testes `TaskPacketTests`, `PacketBuilderTests`, `PacketMemoriesTests`.
- O quê, compose (puro): seções em ordem de prioridade, cortadas do fim até caber em `limit(.packet)` (3000 tokens): 1 `goal` (título, tentativa i de n, "decida e registre no commit": hoje :1500-1501); 2 `check`/`gate` literais (nunca cortados); 3 `slice` (tarefa 3-4); 4 `prior` (resultado da tentativa anterior: `AttemptRecord.failure` + `WorkerReport.summary` da anterior, e `TaskState` renderizado se houver); 5 `memories` (id8 + título, `collie memory get <id8>`, até `limit(.memory)`); 6 `rules` (turnRule/buildRule/commit, dedupadas); 7 `spec` (cortada, resto em `collie memory doc-search`); 8 `report` (linha da tarefa 9). Cada seção cortada deixa a referência recuperável (anti-meta: nada se perde sem rastro). O compose é puro e determinístico (mesma entrada, mesma saída).
- O quê, memórias (`PacketMemories`): foco = `ChecklistFocus.build(workTitle:openTasks:paths:)` (`ChecklistRanking.swift:6`) com título da tarefa, termos de `TaskMemoryTerms.terms` (:17) e `scope`; busca no índice (mesma `MemoryIndex.search` :306 que `memory.task`), `ChecklistRanking.pick` (:38) para pitfalls, mais as decisões do cercado; só título e id8; dedup contra o que M1 já injetou na sessão. **Não** escreve memória nem muda ranking.
- O quê, builder: lê spec (`host.readSpec`), `lastFailure`/notas da própria tarefa, último `AttemptRecord` e relatório da tentativa anterior (`AttemptLog.last`), estado de M2 (`nil` até existir), e chama `compose`. Tudo `Sendable`, sem estado.
- Teste primeiro: `swift test --filter TaskPacketTests` — cabe sempre no orçamento; `check` nunca cortado; ordem de corte; sem texto de memória só id+título; texto de tentativa anterior limpo; determinismo. `swift test --filter PacketMemoriesTests` — memória de outra plataforma sai; tarefa sem termos usa título; teto `.memory`. `swift test --filter PacketBuilderTests` — fixtures de spec/tentativa.
- Pronto: o pacote de uma tarefa típica é ≤ tokens do `prompt` atual na média (ver medição, tarefa 12), e `ContextBudget.tokens(pacote) ≤ 3000` sempre.

### Tarefa 11 — ligar no laço (fluxo D)
- Arquivos: `WorkLoop.swift` (`.ask` :659-663), `WorkLoopCommands.swift` (se o host precisar), `Tests/.../LoopPacketTests.swift`.
- O quê: no `.ask`, `let usePacket = await host.contextPacketEnabled(...)`; se ligado, `PacketBuilder.build(...)`; senão `Self.prompt(...)` exatamente como hoje. Extrair as duas chamadas para um helper `attemptPrompt(...)` mantém `.ask` legível. O fallback em falha da seção anterior.
- Teste primeiro: `swift test --filter LoopPacketTests` com host de teste e `ManualClock`: (a) chave desligada: o prompt enviado é idêntico a `WorkLoop.prompt(...)` (comparação de string); (b) ligada: contém o `check` e termina dentro do orçamento; (c) falha do builder: recua e escreve a nota; (d) tentativa 2 contém a falha da 1.
- Pronto: `swift test --filter WorkLoopTests` continua verde sem edição (confirma que o padrão não mudou).

### Tarefa 12 — ganchos de medição (fluxo D)
- Arquivos: `PacketBuilder` + `AttemptLog` + `MemoryObservability`/`memory stats` (só ler campos novos; nenhum arquivo de M4 tocado).
- O quê: por tentativa, gravar em `AttemptRecord` `tokensIn` real (já vem de `r.tokens`) e `packetTokens` (estimativa `ContextBudget.tokens(pacote)`), `packet: Bool`; por seção, tokens e se foi cortada (uma linha de diário compacta `context: packet 2140 tok (spec cortada, 3 mem)`). Painel (linha de base W0.1, comparação antes/depois): tentativas por tarefa, tarefas na 1ª tentativa, tokens de prompt por tentativa, por agente (inclui Composer 2.5), derivados do `attempts/*.jsonl` por um script de leitura simples (um `swift`/`jq` documentado dentro do spec de medição, não código novo no produto). Sem `swift test` novo além dos de `AttemptRecordTests`.
- Pronto: dá para responder, com o jsonl e `memory stats`, "o pacote reduziu tentativas e tokens?" para pelo menos 20 tarefas em cada braço (ligado/desligado).

## Riscos

- **Pacote maior que o prompt atual** (a spec inteira hoje é injetada; o pacote a corta): risco inverso, tarefa que perde detalhe crítico da spec e falha mais. Mitigação: seção `spec` cortada vira referência de leitura (`ler <path>`), o agente tem a worktree e lê o arquivo; medir 1ª tentativa antes de ligar; a spec inteira só sai do prompt quando a seção citada na tarefa existir.
- **Memória só por referência** agrava "ignora memórias" no agente fraco, que não chama `memory get`. Mitigação: pitfalls de alta relevância (top 1-2) entram com **uma linha de corpo** (≤ 160 B, já limpa) além do título; o resto por referência; ajustar com os números. É decisão a confirmar (pergunta 2).
- **Colisão de nomes** (`TaskState`, `MemoryRef`): quebra de compilação na onda 2 se não resolvida na tarefa 0.
- **Prompt injection**: texto de tentativa anterior, de relatório e de spec é dado de agente/terceiro; sempre `RerailText.clean` + teto; nunca comando. O armazém e o índice só guardam o já limpo.
- **Índice**: reindexar specs a cada tentativa seria caro; reindexa por mtime, fora do caminho quente do `.ask` (tarefa assíncrona, nunca bloqueia o prompt; se o índice não estiver pronto, o pacote sai sem a seção `rag`).
- **Conflito de arquivos**: `WorkLoop.swift` é grande (~136 KB) e só M3 o edita na onda 2; M2 mexe na rotação, que precisa de gancho no mesmo `.ask`/fim de tentativa — combinar o ponto de extensão (`attemptPrompt(...)`, `AttemptLog.append(...)`) com M2 antes, para não editarem a mesma região.
- **`AttemptLog` crescente**: teto de linhas e remoção das mais antigas; dreaming lê o recente.
- **Fallback cego**: se o recuo para o prompt de hoje ocorrer sempre por um bug, ninguém percebe; a nota `context: packet recuado` e o campo `packet: false` no registro tornam isso visível no painel.

## Perguntas abertas (para o dono)

1. Aprovar as 7 mudanças de contrato, em especial o nome novo do struct de estado (colide com `CollieCore.TaskState`) e a posse de `WorkLoop.swift` por M3 na onda 2.
2. Memórias: só id8 + título (contrato C6 literal) ou o top 1-2 pitfalls com uma linha de corpo? Proposta: linha de corpo para pitfalls, para o caso do agente fraco.
3. A fatia de arquivos é só orientação ou tem de ser garantida pelo daemon (`LaneIntegrator`/`BayPrecheck` reprovando edição fora do escopo)? A auditoria da tarefa 4 responde; se não existir, vale um módulo próprio (fora deste plano).
4. `context.packet` por projeto ou por trabalho (`work run --packet`)? Contrato diz projeto; um trabalho A/B parece útil para a medição.
5. Subagentes por `summon` fora do laço: o contrato de relatório vira obrigatório (recusa `reply` sem `report`) ou só convite? Proposta: só convite no primeiro merge.
6. Índice unificado: indexar o repo inteiro de docs (`docs/**`) ou só `specs|plans` + memórias + tentativas? Proposta: só estes, com teto por fonte.
7. Teto de 5000 linhas por trabalho e retenção do `attempts/`: casa com a política de retenção de M1 (7 dias/200) ou é própria? Proposta: própria, mais longa (dreaming precisa de histórico).

## Fora deste plano

Rotação e `TaskState` (M2), orçamento e armazém (M1), dreaming (M4), adaptadores de hook por agente, qualquer mudança de ranking ou ciclo de vida do motor de memória (spec 2026-11-13).
