# Factory bay without its own terminal — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A factory item's bay no longer opens a terminal of its own (`p-<bay>`, a zsh): the Shepherd that started the factory owns each item's work, the loop's agents are summoned by it into the bay, and the loop's notices go to the item's history instead of being typed into a terminal.

**Architecture:** `RouterFabHost` already carries the flow's starter Shepherd (`starter`). `fabOpenBay` stops calling `fabBayShepherd` and puts that starter in `BayRef.starter`. A work opened by the factory is marked `factory: true`, so `WorkStore.active(terminal:)` and the one-open-work rule ignore it: the starter can own one factory work per bay (`wip > 1`) and still its own work. `RouterLoopHost` gains `quiet`, set by `fabPrepareTask`, that turns `taskEnded` and `notifyOwner` into no-ops; the runner already logs each step to the item (`FabRunner.log`).

**Tech Stack:** Swift 6, Swift Testing (`@Test`, `#expect`), the daemon test harness (`withDaemon`, `makeRepo`, `commit`).

**Spec:** this plan's "Decisions" section (agreed in the Collie Factory Main session, 2026-12-17). Why: the bay terminal only existed to be an identity; the work's identity is the starter Shepherd, and records go to a queue (the item's events and the ticket), never to a terminal.

## Decisions

1. No terminal is launched for a factory bay. `fabBayShepherd` is deleted.
2. The owner of every factory work, the summoner of every loop agent, and the `by` of `bay.ready`/`bay.land` is the flow's starter Shepherd (`fabStarters[flow]`, already passed to `RouterFabHost(starter:)`).
3. Loop notices for factory tasks are not typed anywhere. The item's history (`fab.status` → `items[].log`, the History button) and the ticket comments are the record.
4. A factory work never becomes the starter's "active work" (`collie work status` of the starter Shepherd is unchanged).
5. Bays opened before this change keep their `p-<bay>` terminal until the bay closes (`closeBay` still dismisses a starter that lives in the bay).

## Global Constraints

- Only the changed or created tests run, through `--filter`; never the full `swift test` (project rule).
- User-facing strings go through `tr("pt", "en")`.
- `Work` stays decodable from files written before this change: the new field is optional (`Bool?`), absent = `false`.

## Review Focus

1. Two items in the dev lane at once (`wip: 2`) with the same starter: the second task must not close the first item's work. → test in Task 1 (`doisItensMesmoPastor`).
2. The starter Shepherd has its own open work when a factory task starts: its work stays active and untouched. → test in Task 1 (`trabalhoDoPastorIntacto`).
3. The spec file lives in the bay, outside the starter's paddock folder: the loop must still read it. → test in Task 2 (`specDaBaiaLidaPeloPastorDoCercado`).
4. A bay saved in the factory state with an old `p-<bay>` starter is reopened after the upgrade: it keeps working and gets no new terminal. → test in Task 2 (`baiaAntigaMantemPastorAntigo`).
5. The starter Shepherd is in a turn when a factory loop runs: the loop does not wait on it as "someone working" (it is the starter, excluded today). → covered by the existing `tarefaPassaPelaConferencia` once the starter is the paddock Shepherd; Task 2 runs it.

---

### Task 1: Factory works do not count as a terminal's active work

**Files:**
- Modify: `Sources/CollieCore/Work.swift:561-600` (field, init, decoder)
- Modify: `Sources/CollieDaemonKit/Work/WorkStore.swift:58-70` (`active`, `start`)
- Test: `Tests/CollieDaemonKitTests/WorkStoreFactoryTests.swift` (new)

**Interfaces:**
- Produces: `Work.factory: Bool?`; `WorkStore.start(title:terminal:paddockId:branch:bayId:factory:)` with `factory: Bool = false`; `WorkStore.openFactoryWork(bay: UUID) async throws -> Work?` (the open work with `factory == true` and `bayId == bay`).

- [ ] **Step 1: Write the failing tests** in `WorkStoreFactoryTests.swift` (suite `WorkStoreFactoryTests`, a `WorkStore` over a temp folder, as the existing `WorkStore` tests build it):
  - `doisItensMesmoPastor`: `start(..., terminal: s, bayId: a, factory: true)` then `start(..., terminal: s, bayId: b, factory: true)` both succeed; `openFactoryWork(bay: a)?.bayId == a`, `openFactoryWork(bay: b)?.bayId == b`.
  - `trabalhoDoPastorIntacto`: `start(title: "meu", terminal: s, paddockId: p, branch: nil)` then a factory start for `s`; `active(terminal: s)?.title == "meu"`.
  - `fabricaNaoViraAtivo`: only a factory work open for `s`; `active(terminal: s) == nil`.
  - `fabricaRepetidaNaMesmaBaiaRecusa`: two factory starts for the same `s` and bay `a` → the second throws `invalidArgs`.
  - `trabalhoAntigoSemCampo`: decode a `Work` JSON without `factory` → `factory == nil`, and it counts as active.

- [ ] **Step 2: Run them and see them fail**

Run: `swift test --filter WorkStoreFactoryTests`
Expected: compile error (`factory` and `openFactoryWork` do not exist).

- [ ] **Step 3: Implement** `Work.factory` (optional, in `init` with default `nil`, decoded with `decodeIfPresent`). In `WorkStore`: `active(terminal:)` and the one-open-work check in `start` skip works with `factory == true`; `start` with `factory: true` refuses only a second open factory work of the same terminal **and** the same `bayId` (message `"work already open: <title>"`, as today); `openFactoryWork(bay:)`.

- [ ] **Step 4: Run them and see them pass**

Run: `swift test --filter WorkStoreFactoryTests`
Expected: 5 tests pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/CollieCore/Work.swift Sources/CollieDaemonKit/Work/WorkStore.swift Tests/CollieDaemonKitTests/WorkStoreFactoryTests.swift
git commit -m "feat(work): a factory work is never a terminal's active work"
```

### Task 2: The bay opens no terminal; the starter Shepherd owns the item

**Files:**
- Modify: `Sources/CollieDaemonKit/Fab/FabHost.swift` (`fabOpenBay` ~257-276, delete `fabBayShepherd` ~278-296, `fabBay` ~298-306, `fabPrepareTask` ~340-366)
- Modify: `Sources/CollieDaemonKit/WorkLoopCommands.swift` (`RouterLoopHost`: new `var quiet = false`; `taskEnded` ~1275 and `notifyOwner` ~1283 return at once when `quiet`; `readSpec` ~1383 also accepts a path under `dir`)
- Modify: `Sources/CollieDaemonKit/WorkLoopCommands.swift:1100` (`loopSpec(_:starter:also:)`)
- Test: `Tests/CollieDaemonKitTests/RouterFabHostTests.swift`

**Interfaces:**
- Consumes: `WorkStore.start(..., bayId:, factory: true)`, `WorkStore.openFactoryWork(bay:)` (Task 1).
- Produces: `RouterLoopHost.quiet: Bool`; `CommandRouter.loopSpec(_ path: String, starter: UUID, also dir: URL? = nil) async -> String?`.

- [ ] **Step 1: Change the tests in `RouterFabHostTests.swift`**
  - `abreBaiaEPastorIniciador` → rename `abreBaiaSemTerminal`: `bay.starter == pad.shepherd`; no terminal has `bayId == a.id` after `openBay`; after `closeBay(bay)` the starter `pad.shepherd` **is still alive**.
  - `tarefaPassaPelaConferencia`: `w.terminalId == pad.shepherd` and `w.factory == true` (replace `w.terminalId == bay.starter`).
  - new `doisItensEmParalelo`: two `openBay` (items "1" and "2") with the same host; `runLoop` that marks done; run both `runTask` concurrently (`async let`); both return `.passed`; each bay has one closed work.
  - new `specDaBaiaLidaPeloPastorDoCercado`: `d.router.loopSpec(<bay>/.collie-fab/spec-plan.md, starter: pad.shepherd, also: URL(fileURLWithPath: bay.path))` returns the spec text; without `also` it returns `nil`.
  - new `baiaAntigaMantemPastorAntigo`: spawn a Shepherd `p-old` with `bayId` of a bay opened by `openBay` (use `admin.spawn` into the bay, as `FabDelegationTests` does), pass `BayRef(..., starter: <p-old id>)` as `existing` to `openBay`: the returned `starter` is still `p-old`, and no terminal is created.
  - new `avisosNaoVaoParaTerminal`: a `RouterLoopHost` with `quiet = true` and `starter: pad.shepherd`; `await host.taskEnded("[collie] x")` leaves no queued injection for `pad.shepherd` (assert through `d.router.asks` the same way `ModelCommandTests` reads delivered prompts).

- [ ] **Step 2: Run them and see them fail**

Run: `swift test --filter RouterFabHostTests`
Expected: `abreBaiaSemTerminal` fails (a terminal exists in the bay), `tarefaPassaPelaConferencia` fails on `terminalId`, the new ones fail to compile or fail.

- [ ] **Step 3: Implement**
  - `fabOpenBay(starter:item:flow:existing:)`: no `fabBayShepherd`; return `BayRef(..., starter: existing?.starter of a live Shepherd still in that bay, else starter)` (keeps decision 5).
  - Delete `fabBayShepherd`.
  - `fabBay(_:)`: accept a starter that exists, `isShepherd`, and either lives in the bay **or** has `paddockId == bay.paddockId`.
  - `fabPrepareTask`: replace `work.active(terminal:)`/close with `work.openFactoryWork(bay:)`/close; `work.start(..., terminal: place.shepherd, ..., bayId: place.bay.id, factory: true)`; build the host with `quiet = true`.
  - `RouterLoopHost.readSpec` passes `also: dir`; `loopSpec` accepts a path under the starter's project **or** under `also`.

- [ ] **Step 4: Run them and the other factory host suites**

Run: `swift test --filter 'RouterFabHostTests|FabDelegationTests|WorkStoreFactoryTests'`
Expected: all pass. `FabDelegationTests.operariosSomemComABaia` and `tarefaTerminadaLevaOsOperarios` must still pass: `closeBay` keeps dismissing summoned terminals of the bay.

- [ ] **Step 5: Commit**

```bash
git add Sources/CollieDaemonKit/Fab/FabHost.swift Sources/CollieDaemonKit/WorkLoopCommands.swift Tests/CollieDaemonKitTests/RouterFabHostTests.swift
git commit -m "feat(fab): a factory bay opens no terminal; the starter Shepherd owns its work"
```

### Task 3: The item's first task always delegates (independent of Tasks 1-2)

Decision 6 (owner, 2026-12-17): the agent of an item's first task is always a Shepherd that can delegate to other terminals, without the YAML having to say so. Today delegation exists only with `delegate: { workers, agents }` on the step (`docs/referencia.md:1596`); the running `features.yaml` has none, so its `plan` agent cannot `summon`.

**Files:**
- Modify: `Sources/CollieDaemonKit/Fab/FabYAML.swift` (`parse`, line 21: after the steps are built)
- Modify: `Sources/CollieCore/FabDoc.swift` (new `FabDelegate.firstTaskDefault`)
- Test: `Tests/CollieDaemonKitTests/FabYAMLTests.swift`

**Interfaces:**
- Produces: `FabDelegate.firstTaskDefault: FabDelegate` = `FabDelegate(workers: .count(6), agents: [])` (6 = the `expand` ceiling and the manual `summon --shepherd` ceiling, so the Allow's worst case stays bounded).

- [ ] **Step 1: Write the failing tests** in `FabYAMLTests.swift`:
  - `primeiraTarefaDelegaPorPadrao`: a flow with `intake` (source) and `plan` (task, `needs: [intake]`, no `delegate`) → the parsed `plan` has `delegate == FabDelegate.firstTaskDefault`.
  - `tarefaSemNeedsDelegaPorPadrao`: a task with no `needs` and no source → same default.
  - `delegateDoYAMLVence`: `plan` with `delegate: { workers: 2, agents: [claude] }` → kept as written.
  - `tarefaDepoisDeOutraNaoGanhaPadrao`: a task whose `needs` includes another task → `delegate == nil`.
  - `piorCasoContaOsOperarios`: `FabValidator.worstCaseTerminals` of the first flow counts the 6 workers (compare with the same flow carrying `delegate: { workers: 6 }` explicitly: equal numbers).

- [ ] **Step 2: Run them and see them fail**

Run: `swift test --filter FabYAMLTests`
Expected: the three default tests fail (`delegate == nil`).

- [ ] **Step 3: Implement** in `FabYAML.parse`: a `.task` step whose `needs` are empty or name only `source` steps, with `delegate == nil`, gets `FabDelegate.firstTaskDefault`. Applied at parse, so the validator, the Allow's worst case and the runner all see it, and the app's editor writes it out on save.

- [ ] **Step 4: Run them and the round trip**

Run: `swift test --filter 'FabYAMLTests|FabDocRoundTripTests'`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/CollieDaemonKit/Fab/FabYAML.swift Sources/CollieCore/FabDoc.swift Tests/CollieDaemonKitTests/FabYAMLTests.swift
git commit -m "feat(fab): an item's first task delegates by default"
```

### Task 4: Docs

**Files:**
- Modify: `docs/referencia.md:1315` (the sentence "cada item numa baia própria …") and `:1596` (`delegate`)

- [ ] **Step 1:** After line 1315 add: a baia não tem terminal próprio; o Pastor que ligou a fábrica é o dono do trabalho de cada item e invoca os agentes dela; o andamento fica no `fab status` (History) e no ticket. In the `delegate` bullet add: a primeira tarefa do item (sem `needs`, ou só com a fonte) delega por padrão, com até 6 operários, quando o YAML não diz `delegate`.
- [ ] **Step 2: Commit**

```bash
git add docs/referencia.md
git commit -m "docs(fab): bay without terminal; the first task delegates by default"
```
