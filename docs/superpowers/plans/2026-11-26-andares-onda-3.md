# Andares, onda 3 (etapa 2: um laço por andar, vários andares ao mesmo tempo) Implementation Plan

> **For agentic workers:** execução pelo laço do Collie (`collie work run`): cada tarefa abaixo é um arquivo de spec com um check que começa vermelho (`scripts/check-andares-3.sh w3-1|…|w3-7`). Dentro de cada tarefa o ciclo é TDD (teste falhando, implementação, teste passando, commit). Alternativas: superpowers:subagent-driven-development ou superpowers:executing-plans.

**Goal:** Cada andar roda o **seu** laço (`collie work run`, tarefas e orçamento próprios) sobre a **sua** worktree, ao mesmo tempo que o laço do cercado e o de outros andares: cada um reseta só a própria worktree, parar ou falhar um não toca o outro, e `collie work status --all` lista todos. Sem landing (onda 4): o laço de um andar integra na branch do andar e para aí.

**Architecture:** O laço hoje assume **uma worktree por cercado**: a reserva é `loopPaddocks: Set<UUID>` (`CommandRouter.swift:108`), a worktree é `paddock.path` (`WorkLoopCommands.swift:67`), o integrador é um por cercado (`PaddockIntegrators.byPaddock`, `PaddockIntegrators.swift:11`) e `othersWorking`/`harnessLoopRuns` perguntam pelo cercado. A decisão do dono (design, "Decisão do dono (2026-11-26): um laço por andar") fecha isso com **uma identidade de contexto**: `contextId = andarId ?? paddockId` (um UUID só; um uuid de andar nunca colide com o de cercado). `Work` ganha `andarId?`; a reserva do laço, o `dir`, o integrador de lanes, o "outro trabalhando", a harness e o sandbox do laço passam a valer por `contextId`; **sem `andarId` nada muda**. Em volta: lock do daemon por repositório que cobre também o `PaddockManager` (w3-3), fila global de checks (`maxChecks`, w3-4), lease de dispositivo (w3-5) e pin da harness por andar (w3-6).

**Tech Stack:** Swift 6 (SwiftPM), Swift Testing (`@Suite`, `@Test`), módulos CollieCore, CollieProtocol, CollieDaemonKit (`Work/`, `Devices/`), `collie` (CLI).

**Spec:** `docs/superpowers/specs/2026-11-26-andares-design.md` (aprovado; seções "Laços de vários andares", "Entrega em etapas" 2, "Decisões que tomei" e "Validação" etapa 2). A onda 1 (`docs/superpowers/plans/2026-11-26-andares-onda-1.md`) e a onda 2 (`…-onda-2.md`: `admin.spawn --andar` com `--shepherd`) são pré-requisitos.

## Global Constraints
- **Sem `andarId`, o comportamento de hoje fica intacto**: `LoopCommandTests`, `LoopLaneLifecycleTests`, `LoopCancelTests`, `WorkLoopTests`, `LaneIntegrator*Tests`, `HarnessPinTests` e `FieldCommandsTests` continuam passando; um `Work` antigo (sem a chave) abre normal.
- Persistência retrocompatível: `Work.andarId` opcional, chave em `CodingKeys`, decode leniente (`try?`), como `lotId`/`loop` (`Work.swift:583-604`). Nome: `Andar`/`andarId`/`andares`; **nunca `floor`**. A chave do `collie-work.json` é `andares.maxChecks` (o design diz `floors.maxChecks`: é a mesma coisa, no vocabulário que a onda 1 fixou).
- **Um laço por andar, `--parallel 1`**: `work run --parallel N>1` num andar é recusado com a razão ("lanes dentro de andar ficam para depois do limite de checks e do lease"); `--auto-land`/`--queue` num andar também (landing é a onda 4). O laço **do cercado** segue com `--parallel` como hoje.
- Quem inicia o laço de um andar é um **Pastor do andar** (`admin.spawn --andar <n> --shepherd`, w2-1): um sub-Pastor de `summon` continua sem `--andar` (a2). O agente de cada tentativa nasce na worktree do andar, no sandbox estrito do andar: **um terminal de andar nunca escreve fora do andar** (nem o laço, nem o check, nem o integrador).
- Comandos novos: nenhum comando de agente novo; o que for novo é interno do daemon ou admin. Strings novas via `tr(pt, en)`.
- Sem relógio real nem sleep nos testes (portões de continuação, `Rig` com `Daemon` real e agentes `/bin/cat`, como `AndarBusyTests`); só `swift test --filter`; nunca a suíte inteira.
- Mudança no daemon exige revisão independente antes do bundle (regra do projeto); um workspace com laços `running` de antes abre como hoje (a varredura os para como laços do cercado).

## Review Focus
- **Reset:** o `git reset --hard`/`clean` entre tentativas do laço A **nunca** toca a worktree do cercado nem a do andar B (todos os `host.git(…, in: dir)` do `WorkLoop` usam o `dir` do laço; nenhum caminho é recalculado por `paddock.path`). Teste com arquivo sentinela sujo em cada worktree.
- **Reserva:** dois `work run` no mesmo andar: o segundo é recusado; um no cercado e um em cada andar: os três rodam. A reserva é liberada em **todos** os caminhos que hoje liberam `loopPaddocks` (fim, cartão negado, falha de preparo do sandbox, órfã, `work stop`, reinício do daemon).
- **Pausa:** terminal do andar B em turno não pausa o laço A nem o do cercado; terminal do cercado em turno não pausa o laço do andar (cada worktree, seus agentes). Reviewer do laço nunca conta.
- **Harness:** `harnessLoopRuns` só libera os terminais **do próprio laço**; o laço do andar 1 não libera os terminais do andar 2.
- **Checks:** a fila não perde nem duplica vaga com cancelamento, erro e `work stop`; a espera não consome `timeout`; capacidade 1 não deadlocka quando o integrador roda o gate dentro de um check de laço.
- **Lock de worktree:** nenhum caminho adquire o lock duas vezes (a fila não é reentrante: deadlock); `paddock create` concorrente com `andar new` e `lane add` não falha com "commondir".
- **Dispositivo:** o lease não vaza (derivado dos painéis abertos: painel fechado, lease livre); o erro diz **quem** segura.
- Daemon reiniciado com dois laços: a varredura de partida deixa os dois `stopped` (`daemonRestart`, como hoje) e limpa cada um na **sua** worktree; nunca limpa a do andar com o `dir` do cercado.

## File Structure
- `Sources/CollieCore/Work.swift` (modify): `Work.andarId`, `Work.contextId`.
- `Sources/CollieDaemonKit/WorkCommands.swift`, `WorkLoopCommands.swift`, `CommandRouter.swift` (modify): `work.start`/`workRun`/reserva/`dir`/sandbox/`runEngine`/`RouterLoopHost`.
- `Sources/CollieDaemonKit/Work/PaddockIntegrators.swift`, `WorkLoop*.swift`, `Work/WorkStatusText.swift` (modify): integrador por contexto, `othersWorking`, status.
- `Sources/CollieDaemonKit/Work/LaneWorktree.swift`, `PaddockManager.swift` (modify): `serialWorktree`.
- `Sources/CollieCore/ProjectWorkConfig.swift` (modify): `andares.maxChecks`.
- `Sources/CollieDaemonKit/Work/CheckGate.swift` (create): fila global de checks.
- `Sources/CollieDaemonKit/Devices/DeviceLease.swift` (create), `PanelCommands.swift`, `DeviceCommands.swift` (modify): lease por dispositivo.
- `Sources/CollieDaemonKit/HarnessPin.swift`, `AndarCommands.swift` (modify): pin por andar.
- Testes novos em `Tests/CollieCoreTests` e `Tests/CollieDaemonKitTests`.

## Ordem
w3-1 (identidade do laço) → w3-2 (integradores) → w3-3 (lock de worktrees) → w3-4 (checks) → w3-5 (lease de dispositivo) → w3-6 (harness por andar) → w3-7 (aceite de ponta a ponta). w3-3, w3-4, w3-5 e w3-6 não dependem entre si (só da w3-1 e da onda 1); a ordem acima só mantém uma tarefa de cada vez. w3-7 exige todas. Cada uma depende só das anteriores na ordem listada.

## Tarefas
Cada tarefa é um spec em `docs/superpowers/specs/andares-3/w3-N.md` com o check `scripts/check-andares-3.sh w3-N`. Interfaces:
- **w3-1 produz:** `Work.andarId: UUID?`, `Work.contextId: UUID?` (`andarId ?? paddockId`), `CommandRouter.contextId(of: TerminalRecord) -> UUID?`, `loopReaching(…, andar: UUID?)`, `RouterLoopHost.andar: Andar?`, a reserva `loopPaddocks` por contexto.
- **w3-2 consome** w3-1 e **produz:** `PaddockIntegrators.integrator(context:make:)` e `landingIntegrator(paddock:make:)` (a costura do landing).
- **w3-3 produz:** `LaneWorktree.serialWorktree(_ repoRoot:_ body:)` (o `serial` hoje privado, agora a porta única) e o `PaddockManager` por ele.
- **w3-4 produz:** `actor CheckGate` (`withSlot(priority:)`, `setCapacity`, `snapshot`), `ProjectWorkConfig.andares.maxChecks`, `CommandRouter.checkGate`.
- **w3-5 produz:** `actor DeviceLease` (função de decisão pura sobre os painéis abertos) e a recusa em `panel.open device` e nos comandos de dispositivo.
- **w3-6 consome** w3-1 e **produz:** `HarnessPin.key` por andar e `seedAndarPin`.
- **w3-7 consome** tudo e **produz:** `TwoAndarLoopsTests` e a linha `andar` no `work status`.

## Self-review
- Spec (etapa 2): 1 identidade (w3-1), 2 integradores (w3-2; a costura do landing só como função), 3 lock por repositório (w3-3: `serial` **já existe** para lanes/fields/andares; falta o `PaddockManager`), 4 `maxChecks` com fila e prioridade de landing como API (w3-4), 5 lease (w3-5), harness por andar (w3-6), aceite (w3-7). O item 6 do design (memória única por cercado) **já está feito** pela a3 da onda 1.
- Fora desta onda: o landing (pre-check, estados `bloqueado`, `andar land`, risco, PR: as etapas 3 a 5 do design, onda 4 em diante), `--parallel` dentro de andar, o painel de laço do andar no app (o `LoopFloat` segue o terminal que roda o laço, então já cai na aba certa da w2-3).
- Proporção: o plano é um índice; o código vive nos specs e nos testes.
