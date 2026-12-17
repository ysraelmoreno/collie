# Fábrica de software, fatia F1 (documento, validador e tela só de leitura) — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** O Collie lê um `factory.yaml` de `<projeto>/.collie/factories/`, valida e mostra o fluxo (etapas, ações, voltas, avisos) numa tela **somente leitura**, sem executar nada.

**Architecture:** O texto vira um `FactoryDoc` (modelo puro em `CollieCore`, que aceita o formato completo do desenho, inclusive raias, fonte, `expand` e delegação, para as próximas fatias não mudarem o arquivo). O daemon é o único que lê YAML (Yams) e arquivos; o validador é puro e vive em `CollieCore`. O app recebe `FactoryDoc` e a lista de avisos prontos e só desenha. Mesmo padrão de `HerdDoc`/`HerdYAML`/`HerdStore`.

**Tech Stack:** Swift 6.2, swift-testing, SwiftUI, Yams (só em `CollieDaemonKit`).

**Spec:** `docs/superpowers/specs/2026-12-17-factory-graph-design.md` · Referência de comportamento: `docs/superpowers/specs/2026-12-17-factory-graph-preview.html` (`validate`, `maxTerminals`, `layout` e `genYaml` são a implementação de referência; os testes de lá, em Node, descrevem os casos).

**Fora desta fatia (planos próprios depois):** executar (F2), juiz (F3), editor e escrita do YAML (F4), `human`/`land` ligados ao Allow (F5), fábrica ligada, fila e provedores de ingestão (F6 a F10). Nada aqui cria tarefa, terminal, worktree ou rede.

## Global Constraints

- Testes só com `swift test --filter <Suite>`; nunca a suíte inteira; nunca `SandboxGrantTests`/`SandboxProfileTests`.
- Testes novos sem relógio real, `sleep` ou porta fixa. Nenhum `Task.sleep`/`asyncAfter` novo em `Sources/`.
- Depois de mexer em teste: `scripts/ci/lint.sh --tests`. Depois da Task 4: `scripts/ci/check-architecture.sh`.
- Textos de interface e de erro sempre com `tr("pt", "en")`. Sem comentários de código novos.
- Documento: até `FactoryFormat.maxBytes` (256 KiB), até 64 arquivos por projeto, até 200 passos. Chaves em inglês.
- Yams com `exact:`, ligada só a `CollieDaemonKit`. O app nunca lê YAML nem arquivo do projeto.
- Arquivo só dentro do projeto (`ProjectRoot.contains`), sem seguir atalho para fora, como `HerdStore.repo`.
- Todo texto do documento (`name`, `spec`, `criterion`, autores) é dado: a tela o mostra como texto, truncado, nunca como comando.
- Branch própria a partir de `main`; nunca push, merge ou tag sem pedido. Commits terminam com
  `Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>`.
- Repositório público: exemplos e fixtures sem dado real de ninguém.

## Review Focus

1. Tipos trocados em YAML escrito à mão (`wip: "3"`, `max: no`, `delegate: yes`) e chave desconhecida: erro com o número da linha; `max: unlimited` e ausente valem "sem limite" (Task 2).
2. `from`/`produces` com `/` no início, `..` ou `**`, e nome de passo ou etapa com maiúscula, espaço ou repetido: erro de validação com o nome (Task 3).
3. Ciclo em `needs`, `goto` para um passo que não vem antes, passo sem entrada, `land` inalcançável: erro; volta sem `max`, só juiz liberando `land`, fábrica sem orçamento/teto diário, delegação sem limite: aviso, nunca recusa (Task 3).
4. Arquivo em `.collie/factories` que é atalho para fora do projeto, enorme ou inválido: fica fora da lista com um aviso que diz o motivo (Task 4).
5. Texto hostil (`criterion` gigante, `name` com quebra de linha ou sequência de escape) na tela: mostrado truncado e como texto (Task 6).

## File Structure

| Arquivo | Responsabilidade |
|---|---|
| `Sources/CollieCore/FactoryDoc.swift` (novo) | modelo do documento, `FactoryLimit`, `FactoryFormat` |
| `Sources/CollieCore/FactoryValidator.swift` (novo) | `FactoryIssue`, validação pura, terminais no pior caso |
| `Sources/CollieDaemonKit/Factories/FactoryYAML.swift` (novo) | leitor YAML/JSON → `FactoryDoc` |
| `Sources/CollieDaemonKit/Factories/FactoryStore.swift` (novo) | lista `.collie/factories` com os limites de segurança |
| `Sources/CollieDaemonKit/FactoryCommands.swift` (novo), `CommandRouter.swift`, `Sources/CollieProtocol/Commands.swift` | `factory.list`, `factory.get` |
| `Sources/ColliePlugins/FactoryModel.swift`, `FactoryGraphLayout.swift` (novos) | estado e posição dos nós, testáveis |
| `Sources/CollieApp/FactorySheet.swift` (novo), `CommandPalette.swift`, `CollieApp.swift` | tela e ⌘K "Fábrica…" |
| `Examples/factories/feature.yaml` (novo), `docs/referencia.md`, `CHANGELOG.md` | exemplo e documentação |

---

### Task 1: Modelo do documento

**Files:**
- Create: `Sources/CollieCore/FactoryDoc.swift`
- Test: `Tests/CollieCoreTests/FactoryDocTests.swift`

**Interfaces:**
- Produces (todos `public`, `Codable, Sendable, Equatable`):
  - `enum FactoryLimit { case count(Int), unlimited }` (`count` ≥ 1)
  - `struct FactoryDelegate { var workers: FactoryLimit; var agents: [String] }`
  - `enum FactoryThen: String { case human, defer, stop }`
  - `struct FactoryFail { var goto: String; var max: FactoryLimit; var then: FactoryThen; var reset: Bool }`
  - `enum FactoryStepKind`: `.source(provider: String, server: String?, discover: String?, query: String, authors: [String], unverified: Bool)`, `.task(agent: String?, spec: String?, scope: [String], check: String?, produces: String?, delegate: FactoryDelegate?)`, `.expand(from: String, agent: String?, max: FactoryLimit, delegate: FactoryDelegate?)`, `.decide(check: String?, criterion: String?)`, `.review(persona: String?, rounds: Int)`, `.human`, `.land`
  - `struct FactoryStep { var id: String; var needs: [String]; var kind: FactoryStepKind; var onFail: FactoryFail?; var line: Int }` (`onFail == nil` = chamar o humano)
  - `struct FactoryLane { var id: String; var herd: String; var wip: Int; var steps: [String]; var enter, done, fail: String? }`
  - `struct FactoryBudget { var attempts: Int?; var tokens: String?; var minutes: Int?; var daily: String? }` (`nil` = sem limite)
  - `struct FactoryDoc { var name: String; var budget: FactoryBudget; var gate: String?; var lanes: [FactoryLane]; var steps: [FactoryStep]; var isContinuous: Bool }` (`isContinuous` = algum passo `.source`)
  - `enum FactoryFormat { static let maxBytes = 262_144, maxSteps = 200, maxFiles = 64; static func isName(_ s: String) -> Bool }` (`^[a-z0-9][a-z0-9_-]*$`, até 64)

- [ ] **Step 1: Write the failing test** `FactoryDocTests`: `isContinuousComSource` (doc com um `.source` → `true`; sem → `false`), `nomeValido` (`"plan"`, `"fix-1"` sim; `"Plan"`, `"a b"`, `""`, `"-x"` não), `codableIdaEVolta` (um doc com um passo de cada tipo sobrevive a `JSONEncoder`→`JSONDecoder` igual), `limiteSemLimite` (`FactoryLimit.unlimited != .count(3)`).
- [ ] **Step 2: Run** `swift test --filter FactoryDocTests` → FAIL (tipos não existem).
- [ ] **Step 3: Implement** os tipos acima em `FactoryDoc.swift`, só dados (sem YAML, sem validação).
- [ ] **Step 4: Run** → PASS. `scripts/ci/lint.sh --tests`.
- [ ] **Step 5: Commit** `feat(factory): documento da fábrica (modelo)`.

### Task 2: Leitor YAML/JSON

**Files:**
- Create: `Sources/CollieDaemonKit/Factories/FactoryYAML.swift`
- Test: `Tests/CollieDaemonKitTests/FactoryYAMLTests.swift`

**Interfaces:**
- Consumes: `FactoryDoc` e tipos da Task 1.
- Produces: `enum FactoryYAML { static func parse(_ text: String) throws(ProtocolError) -> FactoryDoc }` (internal, como `HerdYAML`).

Chaves da raiz: `name` (obrigatório), `mode` (aceita `continuous`, ignorada: vem da fonte), `budget`, `gate`, `lanes`, `steps`. Passo: `needs`, `agent`, `spec`, `scope` (lista ou texto com vírgulas), `check`, `produces`, `delegate: { workers: N|unlimited, agents: [..] }`, `source: { provider, server, discover, query, accept: { authors, unverified } }`, `expand: { from, agent, max: N|unlimited }`, `criterion`, `review: { persona, rounds, until }`, `human: allow`, `land: true`, `on.fail: { goto, max, then, reset }` ou `on.fail: human`. Etapa: `herd`, `wip`, `steps`, `status: { enter, done, fail }`. `budget: unlimited` ou `{ attempts, tokens, minutes, daily }`. Tipo do passo = qual chave de tipo ele tem; mais de uma, ou nenhuma que defina tipo (`agent`+`spec` = `task`; só `check`/`criterion` = `decide`), é erro. Reaproveitar o estilo de erro de `HerdYAML` (linha, `tr`, chave desconhecida recusada, CRLF/BOM aceitos, tab na indentação recusado).

- [ ] **Step 1: Write the failing test** `FactoryYAMLTests` (cada um com a linha esperada no erro quando for erro): `lePassosDeTodosOsTipos` (o conteúdo de `Examples/factories/feature.yaml`, embutido como string, vira 6 passos e 3 etapas); `maxUnlimitedEAusenteSaoSemLimite`; `delegateAsterisco` (`workers: "*"` também vira `.unlimited`); `chaveDesconhecidaERecusada` (erro cita a chave e a linha); `tipoTrocadoERecusado` (`wip: "3"`, `max: no`, `rounds: abc`); `doisTiposNoMesmoPasso`; `semNome`; `arquivoGrandeDemais` (> `maxBytes`); `crlfEBomLeemIgual`; `tabNaIndentacaoERecusado`; `jsonEquivalenteAoYaml` (o mesmo doc em JSON lê igual); `failHumanSemObjeto` (`on: { fail: human }` → `onFail == nil`).
- [ ] **Step 2: Run** `swift test --filter FactoryYAMLTests` → FAIL.
- [ ] **Step 3: Implement** `FactoryYAML.parse` com `Yams.compose` e as mesmas ajudas de `HerdYAML` (`pairs`, `items`, `text`, `bool`); a que for igual, mover para um tipo compartilhado interno em vez de copiar.
- [ ] **Step 4: Run** → PASS. `scripts/ci/lint.sh --tests`.
- [ ] **Step 5: Commit** `feat(factory): leitor YAML/JSON da fábrica`.

### Task 3: Validador

**Files:**
- Create: `Sources/CollieCore/FactoryValidator.swift`, `Examples/factories/feature.yaml`
- Test: `Tests/CollieCoreTests/FactoryValidatorTests.swift`

**Interfaces:**
- Consumes: `FactoryDoc`.
- Produces (`public`): `struct FactoryIssue: Codable, Sendable, Equatable { enum Level: String, Codable, Sendable { case error, warning }; var level: Level; var step: String?; var message: String }`; `enum FactoryValidator { static func validate(_ doc: FactoryDoc) -> [FactoryIssue]; static func worstCaseTerminals(_ doc: FactoryDoc) -> Int? }` (`nil` = sem teto).

Regras, portadas de `validate()` da prévia (mensagens em `tr`):
- **Erro:** nome de passo ou etapa inválido ou repetido; `needs` ou `goto` para passo inexistente; `goto` que não é um ancestral em `needs` do passo; ciclo em `needs`; passo sem entrada (só `task` e `source` podem ser raiz); `source` com entrada, sem `provider`, ou `mcp` sem `server`; `expand` sem `from`, ou `from`/`produces` com `/` inicial, `..` ou `**`; `decide` sem `check` nem `criterion`; `wip` < 1; passo em duas etapas ou etapa que cita passo inexistente; `land` inalcançável; passo inalcançável.
- **Aviso:** `fail` sem `max`; `land` cujos ancestrais não têm `check` nem `human` (selo "só juiz"); sem `budget` por item; `isContinuous` sem `budget.daily`; `source` sem `authors` e sem `unverified`; `command` sem `discover`; `delegate` sem limite; `expand` sem `max`; `expand.from` sem nenhuma ação anterior com `produces` que combine (curinga `*`/`?` nos dois lados); etapa sem `herd`; passo fora de qualquer etapa quando há etapas; `task` sem `agent`; `review` sem `persona`; `budget.tokens`/`daily` que não casa `^\d+(\.\d+)?[KMB]?$` (erro).
- `worstCaseTerminals`: soma, por etapa, de `wip × (1 + m)`, onde `m` é o maior valor entre os passos da etapa de: `workers` de cada `task` (0 se não delega) e, em cada `expand`, `max × (1 + workers)`. Etapa sem passos conta `wip × 1`. É a `maxTerminals` da prévia: no exemplo, 1 (entrada) + 3 × (1 + max(3, 6 × (1 + 2))) + 1 = **59**. `nil` se algum `workers` ou `max` usado na conta for `.unlimited`.

- [ ] **Step 1: Write the failing test** `FactoryValidatorTests`, um por regra acima (nome = a regra, assert na `level` e num trecho da `message`), mais: `exemploSemErros` (o `feature.yaml` do exemplo, já parseado por helper do teste que monta o `FactoryDoc` em Swift, valida sem nenhum `error`), `terminaisNoPiorCaso` (== 59 para o exemplo; `nil` com `workers: unlimited`), `curingaCombina` (`plan-*.json` com `produces: plan-a.json` não avisa; com `outro.json` avisa).
- [ ] **Step 2: Run** `swift test --filter FactoryValidatorTests` → FAIL.
- [ ] **Step 3: Implement** `FactoryValidator`; função pura, ordem das mensagens estável (por passo na ordem do documento).
- [ ] **Step 4: Create `Examples/factories/feature.yaml`**: o fluxo de features da prévia (fonte `github`, `plan` com `produces: plan.json`, `build` `expand`, `decide`, `review`, `ship`; três etapas; voltas `decide→plan` (3) e `review→build` (2)); nomes genéricos (`maintainer-a`, `backend-team`).
- [ ] **Step 5: Run** → PASS. `scripts/ci/lint.sh --tests`.
- [ ] **Step 6: Commit** `feat(factory): validador e terminais no pior caso`.

### Task 4: Lista de fábricas do projeto

**Files:**
- Create: `Sources/CollieDaemonKit/Factories/FactoryStore.swift`
- Test: `Tests/CollieDaemonKitTests/FactoryStoreTests.swift`

**Interfaces:**
- Consumes: `FactoryYAML.parse`, `FactoryValidator.validate`, `HerdResolver.read`/`HerdResolver.holds`, `ProjectRoot.contains`.
- Produces: `typealias RepoFactory = (id: String, doc: FactoryDoc, text: String, issues: [FactoryIssue])`; `enum FactoryStore { static func repo(root: URL, home: URL) async -> (factories: [RepoFactory], warnings: [String]) }`.

Mesma política de `HerdStore.repo`: só `.collie/factories`, `yaml`/`yml`/`json`, até `FactoryFormat.maxFiles`, `id` = nome do arquivo em slug, repetido ganha `-2`; arquivo ilegível, grande demais, fora do projeto ou que não parseia vira um aviso (`"<arquivo>: <motivo>"`) e fica de fora; arquivo com erros de **validação** continua na lista, com os `issues`.

- [ ] **Step 1: Write the failing test** `FactoryStoreTests` (pasta temporária por teste): `listaOsTresFormatos`, `idRepetidoGanhaSufixo`, `invalidoViraAvisoEFicaFora`, `comErroDeValidacaoFicaNaLista`, `atalhoParaForaDoProjetoEIgnorado`, `arquivoGrandeEIgnorado`, `maisDeSessentaEQuatroArquivosAvisa`, `raizSemPastaDevolveVazio`, `pastaDoHomeNaoEProjeto` (`HerdResolver.holds`).
- [ ] **Step 2: Run** `swift test --filter FactoryStoreTests` → FAIL.
- [ ] **Step 3: Implement** `FactoryStore.repo` espelhando `HerdStore.repo` (mesmas funções de segurança; não duplicar a lógica de listar: extrair o miolo comum só se couber em poucas linhas).
- [ ] **Step 4: Run** → PASS; `scripts/ci/check-architecture.sh`; `scripts/ci/lint.sh --tests`.
- [ ] **Step 5: Commit** `feat(factory): lista as fábricas do projeto`.

### Task 5: Comandos `factory.list` e `factory.get`

**Files:**
- Modify: `Sources/CollieProtocol/Commands.swift` (ao lado de `herd.*`), `Sources/CollieDaemonKit/CommandRouter.swift` (rota `factory.` como `herd.`)
- Create: `Sources/CollieDaemonKit/FactoryCommands.swift`
- Test: `Tests/CollieProtocolTests/CommandsTests.swift` (specs), `Tests/CollieDaemonKitTests/FactoryCommandsTests.swift`

**Interfaces:**
- Produces: `CommandSpec(name: "factory.list", ... params: cwd, warnings, shepherdOnly: true)` devolve `[{id, name, continuous, steps, lanes, errors, warnings}]` (ou `{items, warnings}` com `--warnings`); `CommandSpec(name: "factory.get", ... params: id, cwd)` devolve `{id, name, doc, text, issues, worstCaseTerminals}` (`worstCaseTerminals` ausente = sem teto). Só leitura: nenhum comando cria, aplica ou apaga.

Autorização igual a `herd.list`/`herd.get`: o app com o token de admin lê o `cwd` pedido; um Pastor só o próprio projeto; outro agente recusado. Para um Pastor, o texto devolvido passa pelo mesmo `scrubbed` de segredos do `herd.get`.

- [ ] **Step 1: Write the failing test**: `CommandsTests` (`factory.list`/`factory.get` existem, `shepherdOnly`, exposto ao MCP, params certos) e `FactoryCommandsTests` (`listaDoProjeto`, `getDevolveDocEAvisos`, `idInexistenteENotFound`, `agenteQueNaoEPastorERecusado`, `pastorSoLeOProprioProjeto`, `segredoNoTextoELimpoParaPastor`), com o rig de `HerdRepoTests` como modelo.
- [ ] **Step 2: Run** `swift test --filter FactoryCommandsTests` e `--filter CommandsTests` → FAIL.
- [ ] **Step 3: Implement** os specs e `factoryCommand(_:peer:)` em `FactoryCommands.swift`, roteado em `CommandRouter` pelo prefixo `factory.`.
- [ ] **Step 4: Run** → PASS; `--filter CollieOrientationTests` (a orientação lista comandos); `scripts/ci/lint.sh --tests`.
- [ ] **Step 5: Commit** `feat(factory): comandos factory.list e factory.get`.

### Task 6: Modelo e layout da tela

**Files:**
- Create: `Sources/ColliePlugins/FactoryModel.swift`, `Sources/ColliePlugins/FactoryGraphLayout.swift`
- Test: `Tests/ColliePluginsTests/FactoryModelTests.swift`, `Tests/ColliePluginsTests/FactoryGraphLayoutTests.swift`

**Interfaces:**
- Consumes: `factory.list`/`factory.get` pelo mesmo `call` injetado de `HerdsModel`.
- Produces: `@MainActor final class FactoryModel: ObservableObject { @Published var items: [FactoryItem]; @Published var selected: FactoryDetail?; @Published var error: String?; func reload(cwd:) async; func open(_ id: String, cwd: String) async }`; `enum FactoryText { static func shown(_ s: String, max: Int = 200) -> String }` (quebras de linha e controle viram espaço, corta com `…`); `struct FactoryGraphLayout { struct Place { var id: String; var column: Int; var row: Int; var lane: String? }; static func places(_ doc: FactoryDoc) -> [Place] }` (coluna = profundidade em `needs`, linha = ordem do documento dentro da etapa, etapas na ordem de `lanes`).

- [ ] **Step 1: Write the failing test**: `FactoryModelTests` (`recarregaALista`, `abreUmaFabricaComAvisos`, `erroDoDaemonVaiParaError`, `textoHostilESaneado`: `name` com `\n` e `\u{1b}[31m` e 5 000 caracteres sai numa linha, sem controle, ≤ 200) e `FactoryGraphLayoutTests` (`colunaEProfundidadeDosNeeds`, `etapasNaOrdemDoDocumento`, `semEtapasUmaLinhaPorNo`, `exemploTemSeisColunasEmOrdem`).
- [ ] **Step 2: Run** `--filter FactoryModelTests`, `--filter FactoryGraphLayoutTests` → FAIL.
- [ ] **Step 3: Implement** os dois tipos; `FactoryItem`/`FactoryDetail` são structs simples que decodificam o JSON dos comandos.
- [ ] **Step 4: Run** → PASS; `scripts/ci/check-architecture.sh`; `scripts/ci/lint.sh --tests`.
- [ ] **Step 5: Commit** `feat(factory): modelo e layout da tela`.

### Task 7: Tela somente leitura, ⌘K e documentação

**Files:**
- Create: `Sources/CollieApp/FactorySheet.swift`
- Modify: `Sources/CollieApp/CommandPalette.swift`, `Sources/CollieApp/CollieApp.swift`, `docs/referencia.md`, `CHANGELOG.md` ([Unreleased])
- Test: `Tests/CollieAppTests/` (o que já existir para a paleta: a entrada nova aparece)

**Interfaces:**
- Consumes: `FactoryModel`, `FactoryGraphLayout.places`, `FactoryValidator`/`FactoryIssue` já decodificados no `FactoryDetail`.
- Produces: `struct FactorySheet: View` aberta por ⌘K "Fábrica…" (como `HerdsSheet`): lista de fábricas do projeto à esquerda; à direita o grafo (etapas como bandas, nós por tipo com a frase de resumo, fio de `needs` contínuo, fio `fail` tracejado com `n/máx`), a lista de avisos (erro vermelho, aviso âmbar), os terminais no pior caso ("sem teto" em vermelho) e "Ver o arquivo" recolhido. Nenhum botão que escreva, aplique ou execute.

- [ ] **Step 1: Write the failing test**: entrada "Fábrica…" na paleta existe e abre a folha (no teste que já cobre as entradas da paleta).
- [ ] **Step 2: Run** esse teste → FAIL.
- [ ] **Step 3: Implement** `FactorySheet` seguindo o desenho da prévia (cores e rótulos dos tipos: Fazer, Dividir, Conferir, Revisar, Sua aprovação, Entregar) com `FactoryText.shown` em todo texto vindo do documento; ligar a folha em `CollieApp.swift` e a entrada na paleta.
- [ ] **Step 4: Documentar** em `docs/referencia.md` (formato do arquivo, `factory.list`/`factory.get`, a tela, o que ainda não faz) e uma linha no `CHANGELOG.md` em [Unreleased].
- [ ] **Step 5: Run** o teste da paleta → PASS; `swift build` (o app compila); `scripts/ci/lint.sh --tests`; `scripts/ci/check-architecture.sh`. Conferir a tela de verdade: abrir o app, ⌘K "Fábrica…" com `Examples/factories/feature.yaml` copiado para `.collie/factories/` de um projeto de teste, e uma captura da folha.
- [ ] **Step 6: Commit** `feat(factory): tela somente leitura da fábrica`.

---

## Self-Review

- **Cobertura do desenho (F1):** documento (Task 1), leitor (2), validador e exemplo (3), lista segura (4), acesso pelo daemon (5), tela só de leitura (6, 7). Fora e dito no topo: tudo o que executa.
- **Tipos:** `FactoryDoc`/`FactoryStep`/`FactoryLimit`/`FactoryIssue` definidos na Task 1 e 3 e usados com o mesmo nome nas seguintes; `FactoryText.shown` e `FactoryGraphLayout.Place` só na Task 6 e usados na 7.
- **Proporção:** o plano é menor que o desenho; os corpos ficam com quem implementa, a regra de comportamento está na prévia testada.
- **Risco aberto:** `worstCaseTerminals` precisa bater com a `maxTerminals` da prévia (59 no exemplo); se o implementador achar a fórmula ambígua, o número do teste manda.
