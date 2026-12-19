# Camada de contexto — contrato entre módulos (onda 0)

Data: 2026-12-18. Pai: `2026-12-18-context-layer-design.md` (issue #26). Este arquivo é a fonte da verdade das interfaces entre os módulos 1 a 4. **Mudou uma interface: atualize este arquivo antes de delegar.** Cada plano de módulo cita o contrato pelo número (C1 a C7) e não o redefine.

## Regras gerais

- **Aditivo.** Nada do comportamento atual muda de padrão até a linha de base (W0.1) comparar antes e depois. Cada módulo entra atrás de uma chave em `HarnessConfig`/config do projeto (`context.budget`, `context.state`, `context.packet`, `context.dream`), desligada por padrão no primeiro merge e ligada depois da medição.
- **Texto de agente é dado, não instrução.** Tudo que um agente escreve (estado, relatório, resultado guardado) passa por `RerailText.clean` com teto por campo antes de ser guardado ou reinjetado, como já faz `Handoff`.
- **Nada se perde.** Poda e resumo sempre deixam uma referência recuperável (C1). Dreaming só arquiva.
- **Onde moram os arquivos.** Tipos puros em `Sources/CollieCore/Context/`; serviços e comandos em `Sources/CollieDaemonKit/Context/`; arquivos em disco sob `Paths.root` (`<root>/results`, `<root>/state`, `<root>/attempts`), diretórios 0700, arquivos 0600.
- **Tokens.** Estimativa única `bytes ÷ 4` (a mesma de `memory stats`), função `ContextBudget.tokens(_:)` em C3.
- **Testes.** Só os arquivos tocados, via `--filter`; nunca a suíte completa.
- **Dono de arquivo.** Um arquivo existente é editado por um módulo por onda (tabela "Posse" no fim). Dois módulos precisando do mesmo arquivo: o contrato é estendido aqui primeiro.

## C1 — Armazém de resultados (módulo 1 produz; 2, 3 e 4 consomem)

```swift
public struct ResultRef: Codable, Hashable, Sendable { public var id: String }  // "r-" + 8 hex minúsculos
public struct StoredResult: Codable, Sendable {
    public var ref: ResultRef; public var paddock: UUID; public var source: String   // ex. "collie_run", "work_wait"
    public var createdAt: Date; public var bytes: Int
    public var summary: String          // camada summary, já limpa e dentro do teto
    public var index: [String]          // camada index: linhas curtas (títulos, ids, caminhos)
    public var full: String             // camada full, já limpa; teto duro 256 KiB, cortado com marcador
}
```

- Arquivo: `<root>/results/<paddock id>/<ref.id>.json`. Retenção: 7 dias ou 200 resultados por cercado, o que vier primeiro (o mais antigo sai; `result get` de um removido responde `expired`, sem erro de sistema).
- Comando: `collie result get <id> [--layer index|summary|full] [--lines a:b]`; MCP `result_get` equivalente. Padrão `summary`.
- A referência vale só dentro do cercado que a gerou; outro cercado recebe `not found` (sem vazar a existência).

## C2 — Envelope de saída em camadas (módulo 1)

Uma saída `collie`/MCP acima do orçamento do canal `commandOutput` (C3) vira:

```
<summary, até o orçamento>
… completo: collie result get r-1a2b3c4d  (index | summary | full)
```

Abaixo do orçamento, a saída segue como hoje, sem envelope. O rodapé é fixo (duas línguas via `tr`) para o agente reconhecer o padrão. API: `OutputLayers.wrap(_ text: String, source: String, paddock: UUID, budget: Int) -> String`. Quem emite saída grande chama `wrap`; ninguém mais grava no armazém.

## C3 — Orçamento por canal (módulo 1 produz; todos consomem)

```swift
public enum ContextChannel: String, Sendable, CaseIterable { case orientation, memory, rules, commandOutput, packet, state }
public enum ContextBudget {
    public static func tokens(_ s: String) -> Int          // (utf8.count + 3) / 4
    public static func limit(_ c: ContextChannel) -> Int   // em tokens
}
```

Valores iniciais (a calibrar pela linha de base W0.1; só podem **diminuir** o total injetado): `orientation` 400 (hoje 1500 caracteres ≈ 375), `memory` 1500, `rules` 600, `commandOutput` 1500, `packet` 3000, `state` 1000. A poda de injeção (módulo 1) usa estes limites; `packet` e `state` são só consumidos por 2 e 3.

## C4 — Esquema de estado `AgentState` (módulo 2 produz; 3 e 4 consomem)

```swift
public struct AgentState: Codable, Equatable, Sendable {
    public var version = 1
    public var goal: String                       // ≤ 300 B
    public var decisions: [String]                // ≤ 8 itens, ≤ 160 B cada
    public var done: [String]                     // ≤ 12 itens, ≤ 120 B
    public var failed: [Failure]                  // ≤ 6: {what ≤120 B, why ≤200 B}
    public var next: String                       // ≤ 200 B
    public var refs: [Ref]                        // ≤ 10: .result(ResultRef) | .memory(String id8) | .path(String)
    public var updatedAt: Date
}
```

- Teto serializado: 4096 bytes (o mesmo de `Handoff.maxBytes`); campos excedentes são cortados na escrita, nunca rejeitam a gravação.
- Arquivo: `<root>/state/<work id>.json`; renderização em markdown por `AgentState.render(lang:) -> String` (≤ orçamento `state`).
- Escrita: `collie state set --goal … --decision … --done … --failed what::why --next … --ref …` (cada flag adiciona/substitui o seu campo) e `collie state show`; MCP `state_set`/`state_show`. O daemon também escreve estado sozinho (feito/falhou) a partir do laço, para o agente fraco não precisar escrever nada.
- `Handoff.text` passa a ser renderização de `AgentState` mais os campos que já tem; `collie work handoff` não muda de nome nem de uso.

## C5 — Rotação (módulo 2)

```swift
public enum RotationReason: String, Sendable { case contextSize, turnCount, toolCallCount, manual }
public struct RotationDecision: Sendable { public var rotate: Bool; public var reason: RotationReason? }
```

- Gatilho por tamanho de contexto onde há transcript legível (`ContextAdvice.lastContext`, hoje só Claude); por contagem de turnos e tool-calls onde não há. Limites em `ContextBudget`-irmão `RotationLimits` (calibráveis por agente).
- Ao rotacionar: o daemon grava o `AgentState` (C4), encerra a sessão e abre outra cujo primeiro prompt é o pacote de C6 (módulo 3). Antes do módulo 3 existir, o primeiro prompt é `AgentState.render` mais o objetivo da tarefa.

## C6 — Pacote da tarefa e contrato de relatório (módulo 3 produz)

```swift
public struct TaskPacket: Sendable {
    public static func compose(task: WorkTask, state: AgentState?, memories: [MemoryRef],
                               priorAttempt: AttemptRecord?, budget: Int) -> String   // ≤ limit(.packet)
}
public struct WorkerReport: Codable, Sendable {            // o que um worker devolve
    public var status: String            // done | blocked | failed
    public var summary: String           // ≤ 400 B
    public var refs: [AgentState.Ref]     // detalhe fica em referência
    public var next: String?             // ≤ 200 B
}
```

- Memórias entram por **referência com título** (id8 + título); o corpo é `collie memory get <id>` sob demanda. Só as de maior prioridade para a tarefa, até o orçamento `memory`.
- O relatório é entregue por `collie report --status … --summary … --ref …`; sem ele, o daemon monta um `WorkerReport` do `AgentState` e do desfecho da tentativa.

## C7 — Registro de tentativas (módulo 3 produz; módulo 4 consome)

```swift
public struct AttemptRecord: Codable, Sendable {
    public var work: UUID; public var task: UUID; public var attempt: Int; public var agent: String
    public var outcome: String           // done | failed | deferred | rotated
    public var failure: String?          // ≤ 200 B, limpo
    public var stateRef: String?         // caminho do AgentState gravado no fim
    public var tokensIn: Int?; public var startedAt: Date; public var endedAt: Date
}
```

- Log append-only `<root>/attempts/<work id>.jsonl`. Dreaming (módulo 4) lê **só** isto e o motor de memória; nunca transcritos brutos sem passar pelas regras de `TranscriptChunk.allowed`.

## Onda 0 — o que entra antes das ondas paralelas

- **W0.1 Linha de base.** Roteiro como `2026-11-17-memory-measurement-baseline.md`: tokens injetados por sessão, tamanho médio de saída por comando `collie`, tentativas por tarefa do laço, tarefas na 1ª tentativa e repetição de erro em 14 dias, por agente (inclui Composer 2.5). Entregável: `docs/superpowers/specs/2026-12-18-context-layer-baseline.md`. Sem isso nenhum módulo liga por padrão.
- **W0.2 Tipos do contrato.** Só os tipos e assinaturas de C1 a C7 em `CollieCore/Context/` (sem lógica), mais testes de codificação e dos tetos. Com isso, 1 e 2 compilam em paralelo sem se bloquear.

## Ondas

| Onda | Entra | Depende de |
|---|---|---|
| 0 | W0.1 linha de base, W0.2 tipos | — |
| 1 (paralela) | Módulo 1 (C1, C2, C3) ‖ Módulo 2 (C4, C5) | onda 0 |
| 2 | Módulo 3 (C6, C7) | módulos 1 e 2 |
| 3 | Módulo 4 | módulo 3 gerando C7; linha de base |

## Posse de arquivos por onda (evita conflito entre terminais)

| Arquivo | Onda 1 | Onda 2 | Onda 3 |
|---|---|---|---|
| `Sources/CollieCore/Context/*` | M1: `ContextBudget`, `ResultRef`; M2: `AgentState`, `Rotation` (arquivos separados) | M3: `TaskPacket`, `WorkerReport`, `AttemptRecord` | M4: `Dream*` |
| `Sources/CollieDaemonKit/CollieOrientation.swift` | M1 | — | — |
| `Sources/CollieDaemonKit/InjectionDedup.swift`, `ContextAdvice.swift` | M1 (dedup) / M2 (advice) | — | — |
| `Sources/CollieDaemonKit/Work/Handoff.swift` | M2 | — | — |
| `Sources/CollieDaemonKit/WorkLoopCommands.swift` | — | M3 | — |
| `Sources/collie/MCPServer.swift`, `CLI.swift` | M1 (`result`) e M2 (`state`): **um único PR de registro de comandos por onda, feito por M1; M2 só adiciona as suas linhas depois do merge de M1** | M3 (`report`) | — |
| `Sources/CollieDaemonKit/Memory/Consolidation.swift` | — | — | M4 |

## Revisão 1 (2026-12-18) — consolida os pedidos dos planos dos módulos

**Normativa: onde conflita com o texto acima, esta seção prevalece.** Os planos em `docs/superpowers/plans/2026-12-18-context-m{1..4}-*.md` ainda escrevem `TaskState`: leia como `AgentState`.

1. **Nome.** O struct de C4 é `AgentState` (`TaskState` já é o enum de `CollieCore/Work.swift:3`).
2. **`MemoryRef`** (C6): `{ id8: String, kind: MemoryKind, title: String, line: String? }`; `line` é uma linha curta do corpo (≤ 160 B), só nos 2 pitfalls mais relevantes (ver decisão D1).
3. **C6 `compose`** recebe também `spec`, `attempt` e `tries`; `WorkerReport.status` é enum `done | blocked | failed`.
4. **C7** ganha `packet: String?`, `packetTokens: Int?` (medição do M3), `injected: [String]?` (id8 das memórias entregues) e `store: String?` (repo/loja); retenção mínima do log: **30 dias**.
5. **C1/C2.** Entra o comando interno `result.put` (fora do MCP), usado por `collie_run`, que roda no processo MCP e não conhece o cercado. Terminal sem cercado: **nada é embrulhado**. C2 vale para uma lista fechada de leituras (`memory.search`, `check`, `work.status`, …); `work.wait` e `memory.hook*`/`memory.task` ficam de fora na 1ª fatia.
6. **C3.** `tokens(_:) = (bytes + 3) / 4`, igual a `MemoryEvent.estimate`. O teto efetivo de `orientation` é `min(limit, teto atual de caracteres)`: o total injetado nunca sobe. O teto de `rules` é só **medido** no M1, não aplicado.
7. **Chaves.** Um leitor único, `ContextSwitches`, sobre o objeto `context` de `collie-work.json` (`ProjectWorkConfig`), por projeto: `state` (M2 cria o tipo `ContextConfig`), `budget` (M1 acrescenta), `packet` (M3). `dream` é **por usuário**, ao lado do limite do curador. O plano do M1 que usava `CollieSettings` passa a usar `ContextSwitches`; a métrica `<root>/metrics/context.jsonl` do M1 grava sempre, com o campo `budgetOn`.
8. **C4.** `clamped` recebe a função de limpeza como parâmetro (`RerailText` vive em `CollieDaemonKit`, que `CollieCore` não importa). O estado acumula **por trabalho** (um arquivo por `work id`).
9. **C5.** Acrescenta `RotationLimits` e `RotationPolicy.decide(...)` puros (`nil` ignora o sinal). "Encerra a sessão e abre outra" vale para agentes do laço e do `summon`; em sessão interativa o daemon **só aconselha** (anexa o estado renderizado ao aviso do Stop). Rotação no meio da tentativa (Task 10 do M2) fica adiada até a medição.
10. **Posse de arquivos, acréscimos.** M1: `CommandRouter.swift` (embrulho, onda 1), `MemoryCommands.swift`, `Commands.swift`, `Memory/InjectionDedup.swift` (o caminho certo; não está na raiz). M2: `ProjectWorkConfig.swift`, `WorkLoop.swift` (onda 1, tasks 4 e 6 em sequência), `CommandRouter.swift` (2 linhas, depois do M1), `PluginHookCommand.swift` (1 linha), `PTYProcess.swift`. M3 (onda 2): `Work/WorkLoop.swift` (o prompt do laço sai de `WorkLoop.prompt`, `WorkLoop.swift:1499`; `WorkLoopCommands.swift` só tem o adaptador). M4 (onda 3): `Curator.swift`, `MemoryLearning.swift`, `MemoryDigest.swift`, `MemoryCommands.swift`, `CLI.swift`/`MCPServer.swift`.
11. **Spec de ciclo de vida.** O M4 acrescenta nota em `2026-11-13-memory-lifecycle-design.md` sobre a origem `sonho`.

### Revisão 2 (2026-12-18) — conflitos do roteiro e achados da linha de base

12. **`ContextSwitches` e `ContextConfig`.** M2 (tarefa `1a`) cria os dois, com o parser já reservando `budget` e `packet`; M1 e M3 só preenchem os seus campos. O corpo do contrato lia `HarnessConfig`: vale `ContextSwitches` em todo lugar.
13. **C7 `packet`.** Marcador curto do pacote usado (`nil` = o prompt de hoje). C7 ganha também `model: String?` (ex.: "composer-2.5"): a linha de base mostrou que o Cursor aparece só como `cursor`, sem o modelo, e a camada precisa ser medida por modelo. As métricas do M1 gravam `agent` e `model` por sessão.
14. **C2 e `--json`.** O CLI manda `json: true` nos params do comando; o daemon, vendo isso, não embrulha. O MCP repassa `truncated` e `ref` como campos explícitos. É protocolo novo, de dono M1.
15. **Posse, acréscimos.** `ContextConfig.swift`: M2 (cria) → M1 → M3, uma linha cada, em ondas distintas. M3 na onda 2 também em `MemoryCommands.swift`, `Memory/MemoryIndex.swift`, `CollieProtocol/Commands.swift` e `ShepherdCommands.swift`.
16. **Corpo × revisões.** Onde o corpo e as Revisões 1 e 2 divergem, valem as revisões.
17. **C7 `task: String`** (M3, tarefa 5): `WorkTask.id` é `String` (o id do agente, ex. `"a"`), não `UUID`; `AttemptRecord.task` segue o tipo real. `AttemptRecord.Outcome` fecha os quatro desfechos (outro vira `failed` no `clamped`); `AttemptRecord.line()`/`lines(_:)` são o formato JSONL único; `TaskPacket.marker(_:)` (8 hex, FNV-1a) é o valor de `packet`.

### Decisões (2026-12-18, o dono mandou seguir as recomendações)

- **D1 — decidido.** Pacote da tarefa: id + título + 1 linha de corpo (≤ 160 B) nos 2 pitfalls mais relevantes; o resto por referência. Motivo: só referência agrava o "ignora memórias".
- **D2 — decidido.** Chaves por projeto (item 7), para comparar com e sem a camada.
- **D3 — decidido (escolha do agente).** `--json` nunca é embrulhado: quem pede JSON recebe a saída inteira, como hoje. O envelope C2 vale para texto (CLI) e MCP; no MCP, o resultado embrulhado leva `truncated: true` e `ref` em campos explícitos, sem mudar o tipo do array existente.
- **D4 — decidido.** `report` é convite; o daemon monta o `WorkerReport` sem ele.
- **D5 — decidido (escolha do agente, sem o dono).** A linha `sonho` do digest não emite evento de memória na proposta; o `.created` já sai quando o dono aceita no painel "Revisar", pelo fluxo atual. Nenhum `Kind` novo em `MemoryEvent`, e `memory stats` não conta proposta como "aprendido".

## Fora do contrato

Valores finais dos orçamentos e dos limites de rotação; formato exato da compactação do `full`; critério de "obsoleto" na poda e no dreaming. Cada plano de módulo decide e registra aqui.

## Revisão 3 (2026-12-19, decisões do dono)

- **D6, padrão ligado:** `budget`, `state`, `packet` e `dream` valem para todos os projetos por padrão. `false` explícito por chave fica só como botão de desligar (emergência), não como arquitetura.
- **D7, motor nativo:** os módulos deixam de ser camada lateral e passam a ser parte dos motores do daemon: estado do agente dentro da máquina de tentativas do `WorkLoop`; o pacote de tarefa como o compositor de prompt do laço (o texto antigo some); o envelope de saída como etapa fixa da resposta do roteador; a rotação como política do gerenciador de sessões (`PTYProcess` e ciclo de vida do terminal); o dreaming como fase do ciclo de consolidação. As chaves por módulo saem do caminho de código.
- **D8, rotação age:** em sessões do laço e do `summon` a rotação reinicia a sessão com o estado salvo antes e um pacote novo (nada se perde: estado gravado primeiro, depois o reinício). Em sessões interativas continua só aviso. Gatilhos: C5 (contexto, chamadas de ferramenta, turnos). Cada rotação emite a métrica `contextRotation`.
- **D9, nada em `collie-work.json` (2026-12-19, dono):** o dono não quer os módulos definidos pelo `collie-work.json`. A chave `context` sai de `ProjectWorkConfig`, `ContextSwitches` deixa de ler configuração por projeto e todos os leitores (loop, handoff, advice, state/report, doc-search, wrap) passam a assumir o motor ligado. Sem chave por projeto. Botão de emergência só no daemon, fora do repositório do usuário: a variável de ambiente `COLLIE_CONTEXT=off` lida uma vez no start do `collied` (proposta do Shepherd, a confirmar com o dono). Dreaming idem: sai de `curator/config.json` como chave de produto; o portão de prontidão (D1) é a única guarda.
