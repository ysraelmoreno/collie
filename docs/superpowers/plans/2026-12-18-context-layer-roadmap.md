# Camada de contexto — roteiro de execução (ondas 0 a 3)

Data: 2026-12-18 (issue #26). Contrato: `specs/2026-12-18-context-layer-contract.md` (a **Revisão 1** e D1-D5 prevalecem). Planos: `2026-12-18-context-m1-budget-layers.md`, `m2-state-rotation.md`, `m3-task-packet.md`, `m4-dreaming.md`. Ids de tarefa abaixo são os dos planos (M1 `T1`-`T10`; M2 `1a`, `1`-`9`; M3 `0`-`12`; M4 `1`-`9`). Regra comum a todo terminal: testes só com `--filter`, nunca a suíte completa; commit só depois da revisão do Shepherd.

## Ondas

| Onda | Entra | Gate para começar |
|---|---|---|
| 0 | W0.1 linha de base (docs); W0.2 tipos de C1-C7 em `CollieCore/Context/` (sem lógica) | contrato com Revisão 1 commitado |
| 1 (paralela) | M1 (`T1`-`T10`) ‖ M2 (`1a`, `1`-`9`) | W0.2 mesclada; `swift build` verde na main |
| 2 | M3 (`0`-`12`) | M1 e M2 mesclados; `WorkLoop.swift` sem PR aberto; Tarefa 0 do M3 verde |
| 3 | M4 (`1`-`9`) | M3 mesclado e gravando C7 há ≥ 14 dias; `collie memory dream --dry-run` passa a porta de dados (plano M4); D5 decidida; W0.1 existe |

Ligar qualquer chave por padrão exige a W0.1 comparando antes e depois (contrato). **Nenhuma chave liga em nenhuma onda deste roteiro.**

## Onda 0

- Ordem: `W0.2` primeiro (destrava a onda 1); `W0.1` em paralelo (só docs, entregável `specs/2026-12-18-context-layer-baseline.md`).
- W0.2 cria os tipos citados na Revisão 1: `AgentState`, `ResultRef`/`StoredResult`, `ContextChannel`/`ContextBudget` (assinaturas), `RotationReason`/`RotationDecision`, `MemoryRef` (com `line`), `WorkerReport.Status`, `AttemptRecord` com `packet`, `packetTokens`, `injected`, `store`.
- Terminais: **T-W0a** (W0.1), **T-W0b** (W0.2). Não compartilham arquivo.

## Onda 1: M1 ‖ M2

Ordem por módulo (dependências cruzadas em negrito):

- **M1:** `T1` → (`T2` ‖ `T3` ‖ `T4`) → `T6` → `T7`, `T8`; `T5` só depois da **M2 `1a` mesclada**; `T9`, `T10` depois de `T1`+`T4`+`T5` (mesmo PR no `MemoryCommands.swift`).
- **M2:** `1a` **primeiro de toda a onda** → `1` → (`2` ‖ `3`) → (`4` ‖ `5`) → `6` (`6` só depois de `4`, mesmo `WorkLoop.swift`); `7` (contadores, `PTYProcess`, `PluginHookCommand`) em paralelo desde `1`, mas as 2 linhas de `CommandRouter.swift` só **depois do merge de M1 `T7`**; `8` depois de `3`+`7`; `9` depois de `1`, `2`, `3` e **do PR de registro de M1 (`T6`+`T8`)**.
- Cruzado: M1 `T5` ← M2 `1a`; M2 `7` (CommandRouter) ← M1 `T7`; M2 `9` (registro CLI/MCP) ← M1 `T6`+`T8`. M2 `5` só usa `.result` quando o M1 existir (opcional).

Terminais em paralelo: **T-M2a** ‖ **T-M2b** ‖ **T-M1a** ‖ **T-M1b**. Se a carga pesar, T-M1b roda depois de T-M1a.

Arquivos que forçam serialização (tabela de posse do contrato + item 10):

| Arquivo | Ordem | Motivo |
|---|---|---|
| `CollieCore/Context/ContextConfig.swift` | M2 `1a` → M1 `T5` (1 linha) → M3 (1 linha, onda 2) | um tipo, três chaves; cada dono acrescenta só o seu campo |
| `CollieCore/ProjectWorkConfig.swift` | só M2 `1a` | M1/M3 nunca o editam (chaves `budget`/`packet` já reservadas) |
| `CommandRouter.swift` | M1 `T6`/`T7` → M2 `7` (2 linhas) | embrulho e ramo `result.` primeiro |
| `Commands.swift`, `MCPServer.swift`, `CLI.swift` | M1 (PR único de registro: `result`, `json: true`, `truncated`/`ref`) → M2 `9` (`state`) → M3 (`report`, `--kind`) → M4 (`memory dream`) | um PR de registro por onda |
| `MemoryCommands.swift` | M1 `T9`/`T10` (onda 1) → M3 `8` (onda 2) → M4 `8` (onda 3) | um dono por onda |
| `Work/WorkLoop.swift` | M2 `4` → M2 `6` (onda 1) → M3 `6`/`11` (onda 2, mesmo terminal) | arquivo grande, sem edição simultânea |
| `Work/Handoff.swift`, `Memory/ContextAdvice.swift` | M2 `5`, M2 `8` (arquivos distintos) | só M2 |

**Gate de saída:** M1 e M2 mesclados; testes igualdade com chave desligada verdes (`OutputWrapTests`, `InjectionBudgetTests`, `HandoffTests`, `WorkLoopPromptStateTests`); `scripts/ci/check-architecture.sh` e `lint.sh --tests` (rodados pelo Shepherd).

## Onda 2: M3

- Ordem: `0` (portão) → `5` (tipos, gargalo) → quatro fluxos em paralelo → `10` → `11` → `12`.
  - Fluxo A: `1` → `2` → `9`. Fluxo B: `3` → `4`. Fluxo C: `7` → `8`. Fluxo D: `5`, `6`, `10`, `11`, `12`.
- Cruzado: `6` usa `StateStore` (M2 `3`) e grava `store`/`injected`; `10` usa `ContextBudget` (M1 `T1`), `AgentState` (M2) e o dedup de `InjectionDedup` (M1).
- Terminais: **T-M3d** (`5`, `6`, `10`, `11`, `12`; dono de `WorkLoop.swift`, `PacketBuilder`) ‖ **T-M3a** (`1`, `2`, `9`) ‖ **T-M3b** (`3`, `4`) ‖ **T-M3c** (`7`, `8`). A, B e C começam depois de `5` mesclada.
- Serialização: `Commands.swift`/`CLI.swift`/`MCPServer.swift`: T-M3a registra `report` primeiro; T-M3c só acrescenta `--kind` depois. `PacketBuilder.swift` é só do T-M3d: T-M3b entrega `SliceScope` com o bloco `slice` renderizado e o T-M3d o chama.
- **Gate de saída:** `WorkLoopTests` verde sem edição; `LoopPacketTests` prova prompt idêntico com `context.packet` desligada; `AttemptRecord` gravado em todo fim de tentativa, mesmo com a chave desligada (alimenta o M4).

## Onda 3: M4

- Ordem: `1` → `2` → `3` → `4` (mesmo `DreamGather.swift`); `5` → `6`, `7` (arquivos distintos de `1`-`4`); `8` por último; `9` (docs) a qualquer momento.
- Terminais: **T-M4a** (`1`-`4`, `9`) ‖ **T-M4b** (`5`-`7`); `8` no T-M4a depois dos dois. `Curator.swift` e `MemoryLearning.swift` só T-M4b; `CLI.swift`/`MCPServer.swift` só no fim.
- **Gate de saída:** `DreamScheduleTests` prova `dream` desligada = nenhuma leitura nem chamada; precisão sintética acima do piso.

## Briefs de delegação (um por terminal)

Proibido em **todos**: instalar/reiniciar o app, `bundle-app`, push, commit sem revisão, `swift test` sem `--filter`, build que derrube outros terminais sem aviso ao Shepherd. Branch própria; `collie reply` ao Shepherd ao terminar.

| Terminal | Escopo | Arquivos que possui | Testes (`--filter`) |
|---|---|---|---|
| T-W0a | W0.1 linha de base | `specs/2026-12-18-context-layer-baseline.md` | — |
| T-W0b | W0.2 tipos | `CollieCore/Context/*` (só tipos) | `ContextTypesTests` (codificação e tetos) |
| T-M2a | `1a`, `1`, `2`, `3`, `4`, `5`, `6` (estado e laço) | `ContextConfig`/`ContextSwitches`, `ProjectWorkConfig`, `AgentState`, `Rotation`, `StateStore`, `StateRecorder`, `Handoff`, `WorkLoop` | `ContextSwitchesTests`, `ProjectWorkConfigTests`, `AgentStateTests`, `AgentStateSanitizeTests`, `StateStoreTests`, `StateRecorderTests`, `WorkLoopStateTests`, `HandoffTests`, `WorkLoopPromptStateTests`. **Entregar `1a` primeiro e avisar o Shepherd.** |
| T-M2b | `7`, `8`, `9` (contadores, rotação, comandos) | `TurnCounters`, `RotationDriver`, `ContextAdvice`, `PTYProcess`, `PluginHookCommand`, `StateCommands`; `CommandRouter` (2 linhas) e registro **só depois** dos merges de M1 | `TurnCountersTests`, `PTYProcessBytesTests`, `RotationPolicyTests`, `RotationDriverTests`, `ContextAdviceTests`, `StateCommandTests` |
| T-M1a | `T1`, `T2`, `T3`, `T6`, `T7`, `T8` (armazém e embrulho) | `ContextBudget`, `OutputLayers`, `ResultStore`, `ResultCommands`, `OutputWrap`, `CommandRouter`, `Commands.swift`, `MCPServer`, `CLI` | `ContextBudgetTests`, `OutputLayersTests`, `ResultStoreTests`, `ResultCommandsTests`, `OutputWrapTests`, `MCPSourceTests` |
| T-M1b | `T4`, `T5`, `T9`, `T10` (medição, chave, poda) | `ContextMetrics`, `ContextConfig` (campo `budget`, depois de M2 `1a`), `MemoryCommands`, `CollieOrientation` (teste) | `ContextMetricsTests`, `ContextBudgetSwitchTests`, `InjectionBudgetTests`, `CollieOrientationTests` |
| T-M3d | `0`, `5`, `6`, `10`, `11`, `12` | `TaskPacket`, `AttemptRecord`, `AttemptLog`, `PacketBuilder`, `PacketMemories`, `WorkLoop`, `ContextConfig` (campo `packet`) | `AttemptRecordTests`, `AttemptLogTests`, `TaskPacketTests`, `PacketBuilderTests`, `PacketMemoriesTests`, `LoopPacketTests`, `WorkLoopTests` |
| T-M3a | `1`, `2`, `9` (relatório) | `WorkerReport`, `ReportCommands`, registro de `report` | `WorkerReportTests`, `ReportCommandTests` |
| T-M3b | `3`, `4` (fatia) | `SliceScope` | `SliceScopeTests` |
| T-M3c | `7`, `8` (índice unificado) | `UnifiedIndex`, `MemoryIndex`, `MemoryCommands` (`doc-search --kind`) | `UnifiedIndexTests` |
| T-M4a | `1`-`4`, `9`, depois `8` | `DreamTypes`, `DreamGather`, spec de ciclo de vida, `MemoryCommands` | `DreamTypesTests`, `DreamGatherTests`, `DreamScheduleTests`, `DreamPrecisionTests` |
| T-M4b | `5`-`7` | `Dream.swift`, `Curator.swift`, `MemoryLearning`, `MemoryDigest`, `Consolidation` | `DreamJobTests`, `DreamScheduleTests` |

## Conflitos restantes

1. **`ContextSwitches` sem dono no contrato.** A Revisão 1 (item 7) diz que M2 cria `ContextConfig` e não nomeia quem cria o leitor. Os planos fixam: M2 `1a` cria os dois e reserva `budget`/`packet` no parser. Falta escrever isso no contrato.
2. **`AttemptRecord.packet: String?`** (Revisão 1, item 4) não tem semântica. O M3 propõe um marcador curto do pacote (`nil` = prompt de hoje); precisa de confirmação antes da Tarefa 5.
3. **Tabela de posse incompleta.** Faltam linhas: `ContextConfig.swift` (M2 → M1 → M3, uma linha cada); M3 na onda 2 em `MemoryCommands.swift`, `Memory/MemoryIndex.swift`, `CollieProtocol/Commands.swift`, `ShepherdCommands.swift`. Sem colisão real (ondas distintas), mas o contrato diz "um módulo por arquivo por onda".
4. **`--json` fora do contrato C2.** O daemon hoje não sabe que o cliente pediu `--json`; o plano M1 faz o CLI mandar `json: true` nos params e o MCP repassar `truncated`/`ref`. Isso é protocolo novo e deveria constar em C2.
5. **Texto antigo do contrato ainda no corpo** (`utf8.count / 4`, `TaskState`, `HarnessConfig`, tabela de ondas). A Revisão 1 prevalece, mas um agente que leia só o corpo erra; vale reescrever o corpo.
6. **D5 aberta** (evento `.created` ou `.proposed`): bloqueia M4 Task 6, não a onda 1-2.
7. **Ordem apertada na onda 1:** M1 `T5` espera M2 `1a`, e M2 `7`/`9` esperam M1 `T6`-`T8`. Se um dos dois atrasar, o outro para nesses pontos; os demais tasks seguem livres.
8. **Perguntas ainda do dono:** M1 (teto de `--lines`, expor retenção), M2 (limites de Cursor/Codex, `decisions` do agente), M3 (fatia garantida pelo daemon, escopo do índice), M4 (fase 2, `provisional`, nome do agente).
