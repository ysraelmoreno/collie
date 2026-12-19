# Camada de contexto, módulo 4: Dreaming — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Uma passada offline, barata e limitada, que lê o **registro de tentativas** do laço (C7) e as memórias, acha o
que se repete entre tentativas e trabalhos (o mesmo erro, o mesmo caminho que deu certo) e **propõe** uma armadilha ou um
procedimento. Nunca ativa, nunca apaga: proposta `proposed` + linha no resumo, desfazível.

**Architecture:** Duas fases. (1) **Colher** (puro, sem modelo): lê `<root>/attempts/*.jsonl`, normaliza as falhas,
agrupa entre trabalhos e descarta o que a memória já cobre. (2) **Redigir** (um job `dream` no curador, com orçamento): o
modelo só dá nome e texto ao que a fase 1 achou. Entra pelo mesmo curador, cerca `DADOS`, escopo e resumo da
consolidação; só o gatilho e a origem dos dados são novos.

**Tech Stack:** Swift 6.2, swift-testing. Sem dependência nova, sem vetores.

**Spec:** `docs/superpowers/specs/2026-12-18-context-layer-design.md` (módulo 4) ·
**Contrato:** `docs/superpowers/specs/2026-12-18-context-layer-contract.md` (consome só C7 e o motor de memória; não o redefine)

## Global Constraints

- Testes só com `swift test --filter <Suite>`; nunca a suíte inteira; nunca `SandboxGrantTests`/`SandboxProfileTests`.
- Testes novos sem relógio real, `sleep` ou porta fixa (relógio injetado, como `consolidate(_:now:)`,
  `Consolidation.swift:149`). Nenhum `Task.sleep`/`asyncAfter` novo em `Sources/`.
- Depois de mexer em teste: `scripts/ci/lint.sh --tests`. Textos de interface e de erro com `tr("pt", "en")`.
- **Nada é apagado.** O sonho só escreve registros `proposed` (nunca injetados até aprovados: `Memory.swift`,
  doc de `MemoryStatus`, `Sources/CollieCore/Memory.swift:8`) e linhas de resumo; desfazer reusa `undoDigest`.
- **Texto de agente é dado.** Falhas de tentativa chegam limpas (≤ 200 B, C7), mas vão ao modelo dentro da cerca
  `DADOS-<nonce>` como as outras (`Consolidation.input`, `Consolidation.swift:80`), e a saída passa por
  `CuratorOps.validate` com `CuratorScope` estreito.
- Dreaming **não lê transcrito bruto** (contrato C7). `ConversationCapture` já captura conversa ao vivo, com marca de
  byte e só texto de usuário/agente (`TranscriptChunk.swift:3-7`, `ConversationCapture.swift:114`); isso fica como está.
- Chave `context.dream`, **desligada por padrão** no primeiro merge. Branch própria a partir de `main`; nunca push, merge
  ou tag sem pedido. Commits terminam com `Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>`.
- Repositório público: fixtures sem dado real de ninguém.

## O que o sonho faz que Consolidation/Lifecycle ainda não fazem

Verificado no código (cada item é uma lacuna, não uma duplicação):

| Já existe | Limite medido | O sonho acrescenta |
|---|---|---|
| `Consolidation.clusters` funde/substitui memórias **parecidas do mesmo tipo e escopo** (`Consolidation.swift:45-68`; só `kind` igual, `:51`) | Só enxerga o que **já virou memória**. Um erro que se repete e ninguém salvou não aparece | Parte da **tentativa que falhou** (C7 `failure`), não da memória |
| `TrapCandidates` junta a mesma falha em ≥ 2 tentativas **de um trabalho** (`Work/TrapCandidates.swift:3-9`) | Um trabalho só, só mostra ao dono, "nothing is saved" (`:7`) | Cruza **trabalhos** (≥ 2) e **agentes**, e grava uma proposta revisável |
| `ProcedureDetector.recurring` acha passos em ordem em ≥ 3 trabalhos (`ProcedureDetector.swift:19-38`) | Usa o **título das tasks** de trabalhos fechados (`:131`), não o que de fato deu certo; ignora o agente | Mesma função, alimentada pelo `done[]` do `TaskState` das tentativas `done` (via `stateRef`) |
| Passo (4) do ciclo de vida contesta memória cujas **afirmações** falham (`LifecyclePass.swift:43-62`) | Só checa fato (branch, SHA, caminho) | (Fase 2, depois da medição) correlaciona memória **entregue** com falha repetida |
| Limpeza fria/nota baixa/TTL arquiva (`MemoryCleanup.swift:21-57`, `LifecycleRules.swift:75-86`) | Já automático e desfazível | **Nada novo.** O sonho não arquiva; reusa estas regras. A "arquivar obsoleto" do design guarda-chuva já está feita aqui |

Também **não** repete: `PitfallClasses` absorve instâncias em classes por assunto (`PitfallClasses.swift:160-178`) e
marca candidata a `enforce` com ≥ 3 acertos (`:297-302`). Uma proposta aprovada do sonho entra nessa esteira normal.

Resumo honesto: o sonho é, na essência, **um novo produtor de entradas** (tentativas) para máquinas que já existem
(curador, `proposed`, resumo, desfazer). Por isso o plano é pequeno; o risco está nos dados, não no código.

## O que do motor pausado vale reviver (feat/trust-roadmap, 2026-12-12)

- **Vetores densos (`CollieDense`, `MemoryRecall`, `MemoryGraph`): não.** O dono abortou; o sonho agrupa por texto
  normalizado + Jaccard, igual `MemoryCleanup.words` (`MemoryCleanup.swift:123`).
- **Harness `MemoryQualityTests`** (casos "esta tarefa deve/pode trazer estas memórias", conjunto real fora do git, só
  totais impressos): **sim, a ideia**, para medir precisão das propostas (Task 8). Reescrever pequeno em `main`, sem
  trazer o motor. Antes de copiar, conferir a licença de uso do conjunto real com o dono.
- `docs/superpowers/specs/2026-12-10-memory-quality-design.md`: referência de método; ler, não importar código.

## File Structure

| Arquivo | Responsabilidade | Ação |
|---|---|---|
| `Sources/CollieCore/Context/DreamTypes.swift` | `DreamLimits`, `DreamProposal`, `DreamReadiness` (tipos puros) | criar |
| `Sources/CollieDaemonKit/Context/DreamGather.swift` | fase 1: ler tentativas, normalizar, agrupar, cobrir contra memória | criar |
| `Sources/CollieDaemonKit/Context/Dream.swift` | job `dream`: payload, instruções, `runDreamJob`, gatilho, marca de última passada | criar |
| `Sources/CollieDaemonKit/Curator/Curator.swift:8` | novo `case dream` **no fim** de `CuratorJobKind` (valor em disco: nunca renomear; prioridade = índice, `:9`) | editar |
| `Sources/CollieDaemonKit/Memory/MemoryLearning.swift:198-217` | `source "dream"` e o `case .dream` no despacho de `curate` | editar |
| `Sources/CollieDaemonKit/Memory/Consolidation.swift:152` | chama `dreamIfDue(store)` ao lado de `detectProcedures` | editar (posse M4, contrato) |
| `Sources/CollieDaemonKit/Memory/MemoryDigest.swift:45-55` | ação `sonho` no `eventKind` (resumo + desfazer) | editar |
| `Sources/CollieDaemonKit/MemoryCommands.swift:568` | `memory.dream` (`--dry-run`, `--now`) | editar |
| `Sources/collie/CLI.swift`, `MCPServer.swift` | `collie memory dream` | editar (depois do PR de registro da onda 2) |
| `Tests/CollieDaemonKitTests/DreamGatherTests.swift`, `DreamJobTests.swift`, `DreamScheduleTests.swift` | testes | criar |

Posse (contrato, tabela "Posse de arquivos"): a onda 3 hoje reserva só `Consolidation.swift` e `Dream*` para M4. As
edições em `Curator.swift`, `MemoryLearning.swift`, `MemoryDigest.swift` e `MemoryCommands.swift` exigem **ampliar a
tabela antes de delegar** (ver "Contract changes needed"). Na onda 3 nenhum outro módulo está ativo, então não há conflito.

---

### Task 1: Tipos e chave

**Files:** Create `Sources/CollieCore/Context/DreamTypes.swift` · Test `Tests/CollieCoreTests/DreamTypesTests.swift`

**Interfaces — Produces:**

```swift
public enum DreamLimits {
    public static let minFailureWorks = 2, minFailureAttempts = 3, minSuccessWorks = 3
    public static let jobsPerRun = 3, jobsPerDay = 3, attemptsWindowDays = 30, minNewAttempts = 10
}
public struct DreamProposal: Codable, Equatable, Sendable {   // o que a fase 1 entrega à fase 2
    public enum Kind: String, Codable, Sendable { case pitfall, procedure }
    public var kind: Kind; public var signature: String      // chave estável (dedupe e "já visto")
    public var attempts: Int; public var works: Int; public var agents: [String]; public var samples: [String]  // ≤ 3, ≤ 200 B
}
```

- [ ] **Step 1: teste que falha** (`swift test --filter DreamTypesTests`): `DreamProposal` codifica e decodifica igual;
  `signature` com mais de 160 caracteres é cortada na criação (mesmo teto de `TrapCandidates.signatureMax`,
  `TrapCandidates.swift:10`).
- [ ] **Step 2:** implementar só os tipos (sem lógica de I/O).
- [ ] **Step 3:** a chave `context.dream`: ler pelo mesmo acessor que M1/M2 criaram para `context.budget`/`context.state`
  (contrato, "Regras gerais"). Se o acessor ainda não existir, esta task o cria com os quatro nomes do contrato e só
  `dream` consumido aqui. Teste: ausente = `false`.
- Pronto quando: tipos compilam, chave lê `false` por padrão, `swift test --filter DreamTypesTests` passa.

### Task 2: Colher falhas entre trabalhos (puro)

**Files:** Create `Sources/CollieDaemonKit/Context/DreamGather.swift` · Test `Tests/CollieDaemonKitTests/DreamGatherTests.swift`

**Interfaces — Consumes:** `AttemptRecord` (C7). `TrapCandidates.normalize` (`TrapCandidates.swift:18-25`, reuso, não cópia).

- [ ] **Step 1: testes que falham** (`swift test --filter DreamGatherTests`):
  - `failuresAcrossWorks`: 4 tentativas `failed` com a mesma falha normalizada (números e caminhos trocados) em 2
    trabalhos viram 1 `DreamProposal(.pitfall)` com `works == 2`, `attempts == 4`.
  - `oneWorkIsNotEnough`: 5 tentativas num trabalho só não geram (isso já é `TrapCandidates`).
  - `deferredAndRotatedIgnored`: `outcome` `deferred`/`rotated` não contam como falha.
  - `damagedLineSkipped`: linha corrompida no `.jsonl` é pulada, o resto lê (como `MemoryDigest.all`, `MemoryDigest.swift:84-87`).
  - `windowCut`: tentativa mais velha que 30 dias fica fora; relógio injetado.
- [ ] **Step 2:** `static func failures(_ attempts: [AttemptRecord], now: Date) -> [DreamProposal]`, ordenado por
  `(works, attempts)` decrescente, no máximo `DreamLimits.jobsPerRun` por passada.
- [ ] **Step 3:** `static func readAttempts(dir: URL) -> [AttemptRecord]` (lê `attempts/*.jsonl`, 0600; só arquivos
  regulares, sem seguir link, como `TranscriptChunk.lines`, `TranscriptChunk.swift:44-63`; teto de bytes lido por passada).
- Pronto quando: testes passam; nenhuma chamada de rede nem de modelo no arquivo.

### Task 3: Descartar o que a memória já cobre

**Files:** Modify `DreamGather.swift` · Test `DreamGatherTests.swift`

- [ ] **Step 1: testes** (`--filter DreamGatherTests`): `coveredByActivePitfall` (já existe pitfall ativa com Jaccard ≥ 0.5
  sobre título+corpo: a proposta cai, mesmo limiar `Consolidation.clusterMin`, `Consolidation.swift:19`);
  `coveredByProposed` (já existe proposta pendente com o mesmo assunto: cai); `seenSignature` (assinatura já enviada ao
  curador antes não volta, igual `proceduresSeen`, `ProcedureDetector.swift:102-116`).
- [ ] **Step 2:** `static func uncovered(_ p: [DreamProposal], memories: [MemoryRecord], seen: Set<String>) -> [DreamProposal]`
  usando `MemoryCleanup.words` (`MemoryCleanup.swift:123`). Incluir `archived`/`discarded` na checagem de "visto": uma
  proposta que o dono descartou **não volta** (mesma regra do `promotionUndone`, `LifecyclePass.swift:38`).
- Pronto quando: testes passam; propostas descartadas pelo dono nunca reaparecem.

### Task 4: Colher procedimentos do que deu certo

**Files:** Modify `DreamGather.swift` · Test `DreamGatherTests.swift`

- [ ] **Step 1: testes:** `recurringDoneSteps` (3 trabalhos cujas tentativas `done` têm `TaskState.done` com os mesmos 3
  passos em ordem → 1 `DreamProposal(.procedure)`); `belowThreshold` (2 trabalhos: nada).
- [ ] **Step 2:** `static func procedures(_ attempts: [AttemptRecord], states: (String) -> TaskState?) -> [DreamProposal]`
  chamando `ProcedureDetector.recurring` (`ProcedureDetector.swift:19`) com `ProcedureDetector.step` (`:12`) sobre
  `state.done`. Só `outcome == "done"` e só as `minSuccessWorks` (3, o mesmo `ProcedureDetector.minWorks`, `:7`).
  Estado ilegível (`stateRef` sumiu): a tentativa é pulada, sem erro.
- Pronto quando: mesma sequência que `detectProcedures` já enviou (`:138-142`) não é reenviada (prefixo/subsequência).

### Task 5: Job `dream` (fase 2, uma chamada)

**Files:** Create `Sources/CollieDaemonKit/Context/Dream.swift`; modify `Curator.swift:8`, `MemoryLearning.swift:198-217`
· Test `Tests/CollieDaemonKitTests/DreamJobTests.swift`

- [ ] **Step 1: testes** (`swift test --filter DreamJobTests`):
  - `kindIsLastAndLowestPriority`: `CuratorJobKind.dream.priority` é o maior; os raw values antigos não mudaram.
  - `writesProposedNeverActive`: com `call` falso devolvendo uma op `create` kind `pitfall`, o registro nasce
    `status == .proposed`, `origin` começando com `"sonho"`, id = id do job (retry não grava duas vezes, como
    `runProcedureJob`, `ProcedureDetector.swift:175-182`).
  - `scopeRejectsEverythingElse`: ops `supersede`, `merge`, `score`, `bump`, `create` de outro `kind` são descartadas
    (`CuratorScope(ids: [], scopes: [.project], kinds: [.pitfall, .procedure], maxOps: 1)`).
  - `fenceNeutralizesDados`: falha contendo `DADOS-` não fecha a cerca (como `Consolidation.input`, `:81`).
  - `limitedCuratorNeverActivates`: `curatedBy.trust == .limited` mantém `proposed` (regra E2, `LifecyclePass.swift:86-88`).
- [ ] **Step 2:** `DreamPayload { family, root, proposals: [DreamProposal] }`; `instructions` em `tr(pt, en)` no molde de
  `MemoryLearning.procedureInstructions` (`ProcedureDetector.swift:76-89`): "se a falha repetida é uma armadilha real,
  crie `pitfall` com title, howToApply e body; se é ruído, `{"ops":[]}`; nunca crie `feedback`".
- [ ] **Step 3:** `runDreamJob(_:call:)` espelhando `runProcedureJob` (`ProcedureDetector.swift:165-184`): valida, grava
  `proposed`, `curatedBy` do `out`, devolve `CuratorOps.result`. Acrescentar `case dream` em `CuratorJobKind` (no fim),
  `"dream"` em `source` (`MemoryLearning.swift:198-206`) e o despacho (`:211-217`).
- Pronto quando: testes passam; `swift build` sem aviso de `switch` não exaustivo (`CuratorJobKind` é `CaseIterable`:
  conferir os outros `switch job.kind`).

### Task 6: Resumo e desfazer

**Files:** Modify `MemoryDigest.swift:9,45-55`, `Dream.swift` · Test `Tests/CollieDaemonKitTests/DreamJobTests.swift`

- [ ] **Step 1: testes:** `digestRowForProposal` (uma linha `DigestEntry(action: "sonho", created: [id])` por proposta
  gravada, `reason` com contagem de tentativas/trabalhos); `undoDiscardsProposal` (`undoDigest` marca a proposta
  `discarded`, restaurável; caminho genérico `MemoryDigest.swift:143-168`, sem código novo); `eventKindMapped`
  (`eventKind` devolve `.created` para "sonho"? ver Open questions; teste fixa a escolha).
- [ ] **Step 2:** acrescentar `"sonho"` ao comentário de ações (`:9`) e ao `eventKind` (`:45`). A fonte do evento é
  `"dream"` (`MemoryEventLog.$source`, como `Consolidation.swift:173`), para a medição separar sonho de consolidação.
- Pronto quando: a proposta aparece no painel de Memória como qualquer `proposed` (a esteira de "Revisar" não muda) e o
  desfazer volta ao estado anterior.

### Task 7: Gatilho, orçamento e porta de dados

**Files:** Modify `Consolidation.swift:152`; create parte em `Dream.swift` · Test `Tests/CollieDaemonKitTests/DreamScheduleTests.swift`

- [ ] **Step 1: testes** (`swift test --filter DreamScheduleTests`, relógio injetado):
  - `offByDefault`: `context.dream == false` → `dreamIfDue` não lê nada nem enfileira.
  - `needsNewAttempts`: com < `minNewAttempts` (10) tentativas novas desde a última marca, não roda.
  - `oncePerDay`: duas chamadas no mesmo dia enfileiram uma vez (marca em `<root>/learning/dreams.json`, 0600/0700,
    escrita atômica igual `markConsolidated`, `Consolidation.swift:101-110`).
  - `capsJobs`: no máximo `jobsPerRun` (3) jobs por passada e `jobsPerDay` (3) no dia, por todos os repositórios.
  - `skipsWhenCuratorBusy`: se `curator.queued(...)` já tem ≥ `queueMax/4` (50) jobs, o sonho espera (nunca disputa com
    correção; a prioridade mais baixa já garante a ordem, `Curator.swift:9`).
  - `respectsCuratorCap`: com `cap` do curador atingido, o job fica na fila (comportamento existente,
    `capReason`, `Curator.swift:482-489`); o teste só confirma que o sonho **não** o contorna.
- [ ] **Step 2:** `dreamIfDue(_ store: RepoMemory, now:)` chamado em `consolidate` junto de `detectProcedures`
  (`Consolidation.swift:152`, só quando `store.root != nil`; lote e global ficam de fora como em `detectProcedures`,
  `:121`). Mapear tentativa → store pelo trabalho (`work.list(includeClosed:)` + terminal/cwd), exatamente como
  `detectProcedures` (`ProcedureDetector.swift:121-129`): trabalho em lote ou com terminal sumido não conta.
- [ ] **Step 3:** enfileirar com `dedupe: "dream|<store>|<assinaturas ordenadas>"` (`Curator.enqueue` descarta duplicata
  na fila, `Curator.swift:211-213`).
- Pronto quando: um repositório sem as tentativas de M3 não gasta nenhuma chamada; testes passam.

### Task 8: Comando, medição e conjunto de precisão

**Files:** Modify `MemoryCommands.swift:568` (+ `CLI.swift`/`MCPServer.swift` depois do PR de registro) · Test `DreamScheduleTests.swift`

- [ ] **Step 1: testes:** `dryRunPrintsReadiness` (`memory.dream` com `dryRun` não enfileira, devolve contagens:
  tentativas na janela, falhas, trabalhos, assinaturas com ≥ 3, quantas propostas, quantas já cobertas);
  `nowBypassesNewAttemptsGate` (`--now` ignora só o "≥ 10 novas", nunca a chave nem o teto).
- [ ] **Step 2:** `collie memory dream [--dry-run] [--now]`; MCP `memory_dream`. Saída curta, em camadas (módulo 1
  aplicará o envelope).
- [ ] **Step 3 (medição):** `Tests/CollieDaemonKitTests/DreamPrecisionTests.swift`, no molde de `MemoryQualityTests`
  (conjunto sintético no git, real fora, só totais): dado um conjunto de tentativas rotuladas "armadilha real" /
  "ruído", mede **precisão** (propostas que o rotulador aprovaria) e **cobertura**.
- Pronto quando: `--dry-run` serve de porta de dados (abaixo) e a precisão sintética passa o piso do spec do módulo.

---

## Fluxo "propõe, nunca aplica" e onde aparece

1. Fase 1 acha candidatos (sem modelo). 2. O job `dream` pede ao curador o texto. 3. O resultado é um registro
   `proposed` com `origin: "sonho (tentativas)"` e `curatedBy` do curador. `proposed` **nunca é injetado**
   (`Sources/CollieCore/Memory.swift:8`). 4. Uma linha `sonho` entra no resumo (`MemoryDigest`), com Desfazer. 5. O dono aprova em
   "Revisar" (ativa, vira `reviewed`) ou descarta (não volta, Task 3). 6. Aprovada, a pitfall entra em
   `PitfallClasses`, soma acertos e pode virar candidata a `enforce` (`PitfallClasses.swift:297-302`).

Duas travas já existentes valem sem código: proposta de curador **limitado** nunca ativa por idade
(`LifecyclePass.swift:84-96`, regra E2) e proposta de 14 dias só expira se estiver numa pergunta aberta
(`MemoryCleanup.expireProposals`, `MemoryCleanup.swift:99-112`). O sonho não ativa nada sozinho; o ativador por idade
(passo 6 do ciclo de vida) só atua em propostas **sem** `origin` de curador e com checagens ok: como a do sonho é
"curador", ela espera o dono. Conferir isso num teste (`proposalNeverAutoActivates`, em `DreamJobTests`).

## Agenda e orçamento

- **Quando:** dentro do ciclo diário que já existe (`startConsolidation`: 5 min depois do início, depois a cada 10 min
  só os repositórios devidos, `Consolidation.swift:133-144`; um dia por repositório ou 20 memórias novas,
  `:113-118`). O sonho pega carona: sem timer novo, sem `Task.sleep` novo.
- **Condição extra:** ≥ 10 tentativas novas desde a última passada (`DreamLimits.minNewAttempts`), 1 vez por dia por
  repositório, e só se a chave estiver ligada.
- **Teto de custo:** ≤ 3 jobs por passada e ≤ 3 por dia; 1 chamada por job; entrada ≤ `Curator.inputMax` (12 000,
  `Curator.swift:80`); tempo ≤ 60 s (`:81`); 3 tentativas e depois `failed/` (`:82`). Somam-se ao `cap` diário do
  curador (`Curator.swift:106`, `capReason` `:482`), não o substituem. Prioridade mais baixa: nunca atrasa correção nem
  consolidação. Pior caso: 3 chamadas por dia por usuário (ordem de 12 k caracteres cada), medido por
  `memory stats` (evento `curatorRun` com `job: "dream"`, `Curator.swift:584`).
- **Sandbox:** o curador já roda em perfil Seatbelt próprio, sem escrita na home (`CuratorSandboxProfile.swift:23-24`);
  o sonho não pede nada a mais. A fase 1 roda no daemon e só lê `<root>/attempts` e `<root>/memory`.

## Porta de prontidão de dados (o que M3 precisa ter produzido)

Não ligar `context.dream` antes de `collie memory dream --dry-run` mostrar, no mesmo repositório:

1. M3 em produção ≥ 14 dias, com `AttemptRecord` gravado por todo fim de tentativa (inclui `failure` limpo e `stateRef`).
2. ≥ 30 tentativas na janela, de ≥ 8 trabalhos, ≥ 10 delas `failed`.
3. ≥ 3 assinaturas de falha com ≥ 3 tentativas em ≥ 2 trabalhos **ou** ≥ 1 sequência de passos em ≥ 3 trabalhos.
   Se nada passa disso, o sonho não tem o que fazer e **fica desligado** (resultado válido, não falha).
4. A linha de base W0.1 existe (`2026-12-18-context-layer-baseline.md`) com "repetição de erro em 14 dias" por agente.
5. ≥ 2 agentes distintos nos registros (para o campo `agents` da proposta fazer sentido); com um só, ainda serve.

## Medição

Mesmo painel da linha de base, antes e depois, 14 dias: (a) repetição de erro em 14 dias por agente (meta principal:
cai); (b) tentativas por tarefa; (c) **precisão das propostas** = aprovadas ÷ (aprovadas + descartadas) em "Revisar",
piso 50 % (abaixo disso o ruído custa mais atenção que rende); (d) taxa de proposta já coberta (deve ser ~0 depois da
Task 3); (e) tokens e chamadas do sonho por dia (`curatorRun`, fonte `dream`); (f) tokens injetados por sessão não pode
subir (anti-meta do guarda-chuva: uma pitfall aprovada entra no orçamento `memory` de C3, não por fora dele).

## Contract changes needed

Nenhum item de C1 a C7 é redefinido. Pedidos de extensão, a aprovar antes de delegar a onda 3:

1. **C7 `AttemptRecord`:** campo opcional `injected: [String]?` (id8 das memórias entregues na tentativa). Só a **fase 2
   do sonho** (correlacionar memória entregue com falha repetida) precisa dele; a Task 1-8 não. Se M3 não o gravar, a
   fase 2 fica fora.
2. **C7, local do log:** `<root>/attempts/<work id>.jsonl` não diz de qual **store** a tentativa é. O sonho resolve
   por `Work` → terminal → cwd (como `detectProcedures`). Se M3 puder gravar `store: String?` (a `RepoMemory.key`),
   a Task 7 simplifica e deixa de excluir trabalhos com terminal sumido.
3. **C7, retenção:** dizer que o log de tentativas **não** é podado em menos de 30 dias (a janela do sonho).
4. **Tabela "Posse":** dar a M4, na onda 3, `Curator/Curator.swift`, `Memory/MemoryLearning.swift`,
   `Memory/MemoryDigest.swift`, `MemoryCommands.swift` (edições de uma linha cada, listadas na File Structure) e
   `Sources/collie/CLI.swift`/`MCPServer.swift` (`memory dream`, depois do PR de registro de M3).
5. **Chave:** `context.dream` já está no contrato; falta dizer o **local** (arquivo/struct) onde mora. Depende do que
   M1 criar; ver Open questions.
6. **Spec de ciclo de vida:** o guarda-chuva manda atualizar `2026-11-13-memory-lifecycle-design.md` quando mudar o ciclo
   de vida. O sonho não muda tier nem arquiva, só cria `proposed`; mesmo assim acrescentar uma nota curta de que
   existe uma origem "sonho" (Task final, só docs).

## Riscos

- **Proposta ruim vira ruído.** Mitigação: limiar ≥ 2 trabalhos / ≥ 3 tentativas, cobertura contra memória, "descartado
  não volta", piso de precisão 50 % e desligar se abaixo.
- **Falha normalizada demais ou de menos.** `TrapCandidates.normalize` troca todo número por `#` e todo caminho por
  `<path>`: duas falhas diferentes podem colidir. Mitigação: o curador pode responder `{"ops":[]}` e mostramos as
  amostras (≤ 3) a ele; nunca promover sem o dono.
- **Texto de agente fraco com instrução embutida.** Cerca `DADOS`, `RerailText.clean` (contrato), escopo estreito
  (só `create` pitfall/procedure, 1 op) e `proposed`. O pior caso é uma proposta tola que o dono descarta.
- **Poucos dados.** Se o laço quase não falha, o sonho não produz nada: aceitável, e é por isso que a porta de dados
  existe. Não inventar volume.
- **Vazar entre repositórios/lotes.** O mapeamento tentativa → store descarta lote e terminal sumido; teste
  `crossStoreIsolated` na Task 7 (duas stores, nenhuma proposta cruza).
- **Custo escondido do curador do Cursor.** Cada job custa 1 chamada em qualquer provedor; o teto de 3 por dia vale
  igual. Conferir com `CursorCuratorRunner` no `--dry-run` real.
- **Dependência de M3.** Sem `AttemptRecord` o módulo inteiro é inerte; por isso entra por último.

## Open questions (para o dono)

1. **Onde mora `context.dream`?** `HarnessConfig` (`Sources/CollieCore/HarnessConfig.swift:7`) hoje só conhece `precheck`,
   `edit`, `turnEnd`, `commit`, `guardrails` (`:95`); é por repositório e versionado. Uma chave de **custo** (chama
   modelo) talvez deva ser por usuário, junto do `cap` do curador (`Curator.Config`, `Curator.swift:101-107`). Recomendo
   por usuário; M1 decide o acessor.
2. **Evento da linha `sonho`:** `.created` (nasceu uma proposta) ou `.asked`? `.created` conta como "memória aprendida" nas
   métricas de `memory stats` e infla o número; sugiro novo `MemoryEvent.Kind.proposed`, o que toca o contrato de eventos.
3. **A fase 2 (memória entregue × falha) entra agora ou depois da medição?** Recomendo depois: exige o campo `injected`
   e o risco de contestar memória boa é maior que o de propor pitfall.
4. **Proposta aprovada deve nascer `provisional` no ciclo de vida** (TTL de 60 dias, `LifecycleRules.swift:12`) como as
   demais? Recomendo sim: se ninguém a ler, ela sai sozinha.
5. **Agente em `agents` da proposta:** mostrar o nome do agente fraco no texto da pitfall ("Composer 2.5 erra isso") ajuda
   ou polui o contexto injetado? Recomendo não escrever o nome no corpo; só na linha do resumo.

## Ordem e paralelismo

Tasks 1 → 2 → 3 em série (mesmos arquivos). 4 pode andar em paralelo com 5 (arquivos diferentes). 6 e 7 dependem de 5.
8 por último. Tudo só depois de M3 gerar C7 (onda 3 do contrato) e a porta de dados passar.
