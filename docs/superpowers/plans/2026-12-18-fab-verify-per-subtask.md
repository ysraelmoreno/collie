# Factory: verify each subtask, route failures by cause — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Each `expand` child (and any task) is checked and judged as soon as it ends; a failure caused by the dev work redoes only that subtask (then the plan), a failure caused by load or the environment retries the same subtask without counting and never replans.

**Architecture:** A new step field `verify: { check, judge, spec }` and a split `on.fail: { dev, env }` in the flow YAML. `FabMachine` gets a failure cause on `.failed`, a free bounded retry for `env`, `goto: self` and one escalation hop for `dev`. `FabExpand` copies the mother's `verify` and `on.fail` into every child, filling `{tests}` from the plan. The runner asks the judge agent for a verdict with a `cause`; a check that times out is `env` with no judge.

**Tech Stack:** Swift 6, swift-testing (`@Test`, `#expect`), CollieCore + CollieDaemonKit.

**Spec:** the owner's decisions below (2026-12-18). Evidence: item #14 of flow `features` ran 27 step-works for 8 distinct steps (plan ×4, each `build.*` ×3-4) in 218 min, because `decide` failing sent it back to `plan` and the whole build ran again; every check was `true`.

## Decisions

1. Every subtask's output is evaluated by an agent right after it ends (not one judge over the whole build).
2. The evaluator says why it failed: `dev` (the code or the subtask's spec not met) or `env` (load, timeout, network, flaky test, tooling).
3. `dev`: redo that subtask with the reason in a file, up to `max`; then escalate once to an earlier step (`plan`): the plan itself is wrong.
4. `env`: run the same subtask again, not counted in `budget.attempts` nor in loops, up to `retry`; then `then` (human by default). Never replans.
5. Passed siblings are never redone by a sibling's failure.
6. Flows without `verify` / with the old `on.fail` behave exactly as today.

## Target YAML

```yaml
build:
  needs: [plan]
  expand: { from: plan.json, agent: claude, max: 6 }
  verify: { check: "swift test --filter '{tests}'", judge: claude, spec: docs/fabrica/specs/verify.md }
  on:
    fail:
      dev: { goto: self, max: 2, escalate: { goto: plan, max: 1 } }
      env: { retry: 2, then: human }
```

`plan.json` children gain an optional `tests` (a test filter, e.g. `FabMachineTests|FabYAMLTests`).

## Global Constraints

- Run only the tests named in each task with `swift test --disable-sandbox --filter '…'`; never the whole suite.
- Edit files only with Edit/Write tools (no python/heredoc in the shell: the harness stalls on them).
- User-facing strings through `tr("pt", "en")`, Portuguese first, like the code around them.
- Old documents decode and behave unchanged: every new field optional (`decodeIfPresent` / synthesized optional).
- Commits end with `Co-Authored-By: <your model> <noreply@anthropic.com>`.

## Review Focus

1. A child that fails `env` forever (agent never finishes): `retry` bounds it; the count survives a daemon restart (cursor field) — test in Task 2.
2. After escalating to `plan`, the re-expanded children reuse the same ids: their old `retries`/loops must be cleared by the loop back, or the new round starts exhausted — test in Task 2.
3. A judge reply without `cause`, or with an unknown one, is `dev` (the conservative route) — test in Task 4.
4. `{tests}` comes from an agent-written file and lands in a shell command: only `[A-Za-z0-9_.|/-]`, at most 200 chars, substituted inside the single quotes the template already has; anything else refuses the whole plan — test in Task 3.
5. A check killed by its timeout is `env` without spending a judge run — test in Task 4.

---

### Task 1: Model, YAML, validator, writer

**Files:**
- Modify: `Sources/CollieCore/FabDoc.swift` (`FabFail`, `FabStep`, new `FabVerify`, `FabRetry`, `FabEscalate`, `FabCause`)
- Modify: `Sources/CollieCore/FabMachine.swift` (only the `FabEventIn.failed` signature and its matches; no logic)
- Modify: `Sources/CollieDaemonKit/Fab/FabYAML.swift` (`stepKeys`, step parse ~line 200, `onClause` line 332)
- Modify: `Sources/CollieCore/FabValidator.swift` (goto rule line 291)
- Modify: the doc writer that `FabDocWriterTests` covers (emit `verify` and the split `on.fail`)
- Test: `Tests/CollieDaemonKitTests/FabYAMLTests.swift`, `Tests/CollieCoreTests/FabValidatorTests.swift`, `Tests/CollieCoreTests/FabDocWriterTests.swift`, `Tests/CollieDaemonKitTests/FabDocRoundTripTests.swift`

**Interfaces (Produces):**
```swift
public enum FabCause: String, Codable, Sendable, Equatable { case dev, env }
public struct FabVerify: Codable, Sendable, Equatable { public var check: String?; public var judge: String?; public var spec: String? }
public struct FabRetry: Codable, Sendable, Equatable { public var retry: Int; public var then: FabThen }      // then default .human
public struct FabEscalate: Codable, Sendable, Equatable { public var goto: String; public var max: FabLimit } // max default .count(1)
// FabFail gains: public var env: FabRetry?; public var escalate: FabEscalate?   (old fields = the dev route; goto "" = no dev route)
// FabStep gains: public var verify: FabVerify?   (in == too)
// FabEventIn: case failed(String, String, FabCause = .dev)
public static let fabSelf = "self"   // on FabFail: goto/escalate value meaning "this step"
```

- [ ] **Step 1: Write the failing tests**
  - `FabYAMLTests.verifyEOnFailDividido`: the Target YAML parses to `verify == FabVerify(check: "swift test --filter '{tests}'", judge: "claude", spec: "docs/fabrica/specs/verify.md")`, `onFail.goto == "self"`, `onFail.max == .count(2)`, `onFail.escalate == FabEscalate(goto: "plan", max: .count(1))`, `onFail.env == FabRetry(retry: 2, then: .human)`.
  - `FabYAMLTests.onFailAntigoIgual`: `on: { fail: { goto: plan, max: 3, then: human } }` parses as before (`env == nil`, `escalate == nil`).
  - `FabYAMLTests.soEnv`: `on: { fail: { env: { retry: 1 } } }` → `goto == ""`, `env.retry == 1`, `env.then == .human`.
  - `FabYAMLTests.verifyChaveDesconhecida`: `verify: { foo: 1 }` → error "unknown key".
  - `FabValidatorTests.gotoSelfValido`: `goto: self` and `escalate.goto` an ancestor → no error; `escalate.goto` not an ancestor → error; `env.retry` 0 or above 5 → error; `verify` on `decide`/`review`/`human`/`land`/`source` → error; `verify.judge` without `spec` → error; `{tests}` in `verify.check` on a plain `task` → warning ("{tests} só é preenchido nas subtarefas de um expand").
  - `FabDocWriterTests.escreveVerifyEDividido` + `FabDocRoundTripTests`: write → parse gives the same doc for the Target YAML.

- [ ] **Step 2: Run, see them fail**

Run: `swift test --disable-sandbox --filter 'FabYAMLTests|FabValidatorTests|FabDocWriterTests|FabDocRoundTripTests'`
Expected: compile errors on the new types.

- [ ] **Step 3: Implement.** Add the types; `"verify"` to `task` and `expand` keys; `onClause`: when the `fail` map has a key `dev` or `env`, read `dev` with the old fields plus `escalate`, and `env` as `{retry, then}`; otherwise the old form. Validator: resolve `self` to the step's own id before the ancestor rule (a step is allowed as its own target). Change `FabEventIn.failed` to three values with `.dev` default and fix every pattern the compiler flags (`case .failed(let id, _, _)`), no behavior change.

- [ ] **Step 4: Run them and `FabMachineTests`** (the signature change must not move anything)

Run: `swift test --disable-sandbox --filter 'FabYAMLTests|FabValidatorTests|FabDocWriterTests|FabDocRoundTripTests|FabMachineTests'`
Expected: all pass.

- [ ] **Step 5: Commit** — `feat(fab): verify and a dev/env on.fail in the flow document`

### Task 2: The machine routes by cause (after Task 1; parallel with 3 and 4)

**Files:**
- Modify: `Sources/CollieCore/FabMachine.swift` (`FabItemCursor` new `retries: [String: Int]?`; `pass`, `fail`, `loopBack`, `begin`)
- Test: `Tests/CollieCoreTests/FabMachineTests.swift`

**Interfaces:** Consumes Task 1's types. Produces no new public API beyond `FabItemCursor.retries`.

- [ ] **Step 1: Write the failing tests** (docs built inline, as the file already does)
  - `envRepeteSemContar`: task `a` with `on.fail.env.retry 2`; `.failed("a", "x", .env)` → effects `[.runTask("a")]`, `failures == 0`, `retries["a"] == 1`; a third env failure → `.askHuman("a")` (then human).
  - `envSemConfigValeComoDev`: no `env` in `on.fail` → `.failed(…, .env)` behaves like `.dev` today.
  - `devGotoSelfRefazSoAFilha`: steps `plan → build.a, build.b → decide`, `build.a` with `goto self max 2`; `build.b` passed; fail `build.a` `.dev` → `.runTask("build.a")`, `passed` still has `build.b`.
  - `devEstouraEEscala`: third dev failure of `build.a` → loop back to `plan` (`.runTask("plan")`, `build.b` no longer passed); a fourth (after the second round) with `escalate.max 1` used → `then` (human).
  - `voltaLimpaRetries`: after escalation to `plan`, `retries` and `loops` of every step in the closure are gone.
  - `tarefaComVerifyChecaEJulga`: task with `verify {check: "t", judge: claude, spec: s}`: pass run → `.check(id)`; pass check → `.judge(id)`; pass judge → passed.
  - `cursorAntigoSemRetries`: a cursor JSON without `retries` decodes (`retries == nil`).

- [ ] **Step 2: Run, see them fail** — `swift test --disable-sandbox --filter FabMachineTests`

- [ ] **Step 3: Implement**
  - `fail(id, cause)`: if `cause == .env`, `let r = s.onFail?.env`: `n = retries[id]+1`; `n <= r.retry` → `retries[id] = n`, `stage[id] = nil`, `begin(s)` (no `failures += 1`); else apply `r.then`. Without `r`, fall through to the dev path.
  - Dev path: resolve `goto == fabSelf` to `id`. When `max` is used up and `escalate` is set: key `id + ">>" + escalate.goto`, same counting with `escalate.max`, `loopBack` to it; when that is used up too, `f.then`.
  - `loopBack`: clear `retries` and `loops` for every id in the closure.
  - `pass`: a step with `verify`: `.run → .check` when `verify.check` is set, `→ .judge` when `verify.judge` is set (from `.run` if there is no check, from `.check` otherwise); `effect(.judge)` stays `.judge(id)`.

- [ ] **Step 4: Run** — `swift test --disable-sandbox --filter 'FabMachineTests|FabTriageMachineTests'` → all pass.
- [ ] **Step 5: Commit** — `feat(fab): retry env failures free, redo only the failed subtask, escalate once`

### Task 3: Children inherit verify and on.fail; `tests` in the plan (after Task 1; parallel)

**Files:**
- Modify: `Sources/CollieDaemonKit/Fab/FabExpand.swift` (`FabPlanTask.tests`, `keys`, `parse`, `plan`)
- Test: `Tests/CollieDaemonKitTests/FabExpandTests.swift`

- [ ] **Step 1: Write the failing tests**
  - `filhaHerdaVerifyEOnFail`: expand with the Target `verify`/`on.fail`; plan `[{id:"a", …, tests:"FooTests|BarTests"}]` → child `build.a` has `verify.check == "swift test --filter 'FooTests|BarTests'"`, `verify.judge/spec` copied, `onFail` equal to the mother's (with `goto: self` kept literal).
  - `testsComCaractereProibidoRecusaPlano`: `tests: "x'; rm -rf ~"` → plan refused whole (error names `tests`).
  - `semTestsComTemplateRecusa`: `verify.check` has `{tests}` and a child has no `tests` → refused ("'a' precisa de tests").
  - `semVerifyNadaMuda`: expand without `verify` → children as today (`check == nil`, `onFail == nil`).

- [ ] **Step 2: Run, see them fail** — `swift test --disable-sandbox --filter FabExpandTests`
- [ ] **Step 3: Implement.** `keys` += `"tests"`; `tests` must match `^[A-Za-z0-9_.|/-]{1,200}$`; in `plan`, child `verify` = mother's with `{tests}` replaced; child `onFail` = mother's `onFail`.
- [ ] **Step 4: Run** — `swift test --disable-sandbox --filter 'FabExpandTests|FabRunnerTests'` → pass.
- [ ] **Step 5: Commit** — `feat(fab): expand children carry the mother's verify and on.fail`

### Task 4: Judge with a cause; the runner reports it (after Task 1; parallel)

**Files:**
- Modify: `Sources/CollieDaemonKit/Fab/FabJudge.swift` (`FabVerdict.cause`, `decode` keys, the judge prompt asks for `cause`)
- Modify: `Sources/CollieDaemonKit/Fab/FabRunner.swift` (`perform`: `.runTask`, `.check`, `.judge` lines 464-498; `Self.command`)
- Modify: `Sources/CollieDaemonKit/Fab/FabHost.swift` (`TaskOutcome.failed(String, FabCause = .dev)`; `fabTaskEnded` maps the loop's stop reason)
- Test: `Tests/CollieDaemonKitTests/FabJudgeTests.swift`, `Tests/CollieDaemonKitTests/FabRunnerTests.swift` (with `FabFakeHost`), `Tests/CollieDaemonKitTests/RouterFabHostTests.swift`

**Interfaces:** Produces `FabVerdict.cause: FabCause?`; `TaskOutcome.failed(String, FabCause = .dev)`.

- [ ] **Step 1: Write the failing tests**
  - `FabJudgeTests.vereditoComCausa`: `{"nonce":n,"pass":false,"reason":"r","evidence":[],"cause":"env"}` → `cause == .env`; without `cause` → `nil`; `"cause":"x"` → `nil` (not refused).
  - `FabRunnerTests.julgamentoDaTarefaUsaSpecDoVerify`: task with `verify.spec` file in the bay → the fake host's `judge` gets that file's text as criterion; verdict `fail` + `.env` → event `.failed(id, _, .env)`; no cause → `.dev`.
  - `FabRunnerTests.checkFalhoPedeCausaAoJuiz`: check exits 1, step has `verify.judge` → judge called once with the check output in the criterion; its cause goes on the event.
  - `FabRunnerTests.checkEstouradoEEnvSemJuiz`: check hits its timeout → `.failed(_, _, .env)`, judge not called.
  - `RouterFabHostTests.tarefaQueEstourouTempoEEnv`: a loop stopped by timeout (or its agent gone, or prompt not delivered) → `TaskOutcome.failed(_, .env)`; a check failure in the loop → `.dev`.

- [ ] **Step 2: Run, see them fail** — `swift test --disable-sandbox --filter 'FabJudgeTests|FabRunnerTests|RouterFabHostTests'`
- [ ] **Step 3: Implement.** Accept `cause` as an optional key in `decode`; the prompt line: `"cause": "dev" se o defeito é do código ou do spec não cumprido, "env" se veio de carga, tempo, rede, teste instável ou ferramenta`. `Self.command(s)` prefers `s.verify?.check`. `.judge` for a `task`: criterion = the `verify.spec` file read from the bay (same reader as `fabPrepareTask`'s spec). `.check` failure: timed out → `.env`; else with `verify.judge` → judge with the output appended, use its `cause` (default `.dev`). `fabTaskEnded`: classify by the loop's stop reason (see `WorkLoopState`'s stop reason): timeout, agent gone, prompt not delivered → `.env`.
- [ ] **Step 4: Run** — same filter → pass.
- [ ] **Step 5: Commit** — `feat(fab): the judge names the cause of a failure; timeouts are env`

### Task 5: Specs, docs, the live flow (after 2-4)

**Files:**
- Create: `docs/fabrica/specs/verify.md` (on the paddock branch `collie/collie-factory`: the factory's bays are cut from it)
- Modify: `docs/fabrica/specs/plan.md` (each subtask must carry `tests`)
- Modify: `docs/referencia.md` (the "Delegação e `expand`" section and the `on.fail` paragraph ~1386)
- Modify (owner copies; agents cannot write `.collie/**`): `.collie/factories/features.yaml` → the Target YAML for `build`; `decide.on.fail.goto` → `build`.

- [ ] **Step 1:** `verify.md`: read the subtask spec (`.collie-fab/plan-<id>.md`), the diff of this subtask's commits and the check output; answer `pass` only when the spec is met and the tests it names pass; on fail, `cause: env` only with evidence of load/time/network/flaky/tooling, else `dev`; `reason` says what to fix, for the next attempt.
- [ ] **Step 2:** `plan.md`: add `tests` (test filter of the suites that prove the subtask) to the format and the rules.
- [ ] **Step 3:** docs; commit — `docs(fab): verify per subtask and failure causes`
- [ ] **Step 4:** Restart `features` with the new YAML; compare the watcher report (`fab-watch/report.md`: reruns, wall, agent min, tokens per item) for the next 2 items against #14.
