# Fábrica de software (fluxo completo) — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** O dono desenha, num arquivo ou no editor/assistente, um fluxo de agentes (etapas, ações, voltas, juiz, Allow, entrega) e liga a fábrica: ela puxa tarefas de uma fonte (GitHub, comando, MCP, pasta), roda cada item numa baia própria e devolve o status à fonte.

**Architecture:** Um documento (`FabDoc`, YAML/JSON em `<projeto>/.collie/factories/`) lido só pelo daemon. Uma máquina de estados pura (`FabMachine`) decide o próximo passo de cada item; um ator (`FabRunner`) executa os efeitos pelas primitivas que já existem (baia por item, `WorkLoop`/`WorkStore` para fazer e conferir, juiz isolado no molde de `BayCurator.judge`, Allow por `AppCard`, entrega por `bayLandFlow`). Estado durável em `<raiz>/fab/`. O app só desenha e escreve texto, como em rebanhos (`HerdDoc`/`HerdEditorView`).

**Tech Stack:** Swift 6.2, swift-testing, SwiftUI, Yams (só `CollieDaemonKit`).

**Spec:** `docs/superpowers/specs/2026-12-17-factory-graph-design.md` · Referência de comportamento: `docs/superpowers/specs/2026-12-17-factory-graph-preview.html` (`validate`, `maxTerminals`, `layout`, `genYaml`, o assistente e a réplica da página Rebanhos; os testes em Node descrevem os casos).

## Entrega

Sete partes, cada uma funciona e se testa sozinha; a ordem é a das fatias do desenho (F1 a F10). Não há "meio" desligado: a parte seguinte só acrescenta.

| Parte | Tarefas | Entrega | Fatia |
|---|---|---|---|
| A. Documento | 1–4 | ler, escrever, validar | F1 |
| B. Comandos e tela de leitura | 5–7 | `fab.*` e o grafo na tela | F1 |
| C. Editor e assistente | 8–11 | desenhar e criar (arrastar, desfazer, 4 telas) | F4, §10 |
| D. Motor | 12–16 | rodar agente/conferir/paralelo, voltas, Allow | F2 |
| E. Juiz, humano, entrega | 17–18 | `criterion`, revisão em rodadas, `human`, `land` | F3, F5 |
| F. Fábrica ligada | 19–23 | etapas, fonte, status, teto diário | F6, F7, F8 |
| G. Delegação e `expand` | 24–26 | operários, planejamento dinâmico, pasta | F9, F10 |

## Global Constraints

- Testes só com `swift test --filter <Suite>` (com `--disable-sandbox`); nunca a suíte inteira; nunca `SandboxGrantTests`/`SandboxProfileTests`.
- Testes novos sem relógio real, `sleep`, `waitFor`/`pollUntil`, `.timeLimit` ou porta fixa: esperar por evento (`Arrivals`, `Hold`, `ManualClock`, `WorkStore.changed(since:)`). Nenhum `Task.sleep`/`asyncAfter`/`.sleep(for:)` novo em `Sources/` (a espera do ticker passa por `WorkLoop.nap(_:on:)`, o único ponto de espera do laço).
- Depois de mexer em teste: `scripts/ci/lint.sh --tests`. Ao fim de cada tarefa que cria arquivo em `Sources/`: `scripts/ci/check-architecture.sh`.
- Textos de interface e de erro sempre com `tr("pt", "en")`. Sem comentários de código novos.
- Prefixo de código `Fab*` (nunca `Flow*`: colide com `FlowEvent`, `FlowRunner`, `FlowStep`… da rede e dos dispositivos) e comandos `fab.*` / `item.*`: **`factory` já existe no Collie** (`Paddock.factory`, `FactoryProfile`, `factory.land`, `factory.doctor|verify|ratchet|bait`, `FactoryCommands.swift`, `SheetKind.factory`, "Fábrica…" na paleta). Nada novo usa essas palavras em tipo, comando ou arquivo. A pasta do documento segue o desenho: `.collie/factories/`.
- Documento: até 256 KiB, 64 arquivos por projeto, 200 passos; chaves em inglês; arquivo só dentro do projeto (`ProjectRoot.contains`), sem seguir atalho para fora; todo texto do documento é dado, mostrado truncado e nunca como comando.
- **Nada obrigatório:** orçamento (`attempts`/`tokens`/`minutes`), `max` das voltas, teto diário, `workers` e `max` do `expand` são opcionais; ausente = sem limite = aviso (vermelho no Allow), nunca recusa.
- Segurança da fonte: texto de item é entrada de terceiros; vai ao agente como arquivo `item.md`, nunca em linha de comando nem em prompt de sistema; `accept.authors` filtra antes de qualquer agente; fonte sem filtro exige `accept: {unverified: true}`.
- A fábrica nunca se aplica nem se liga sozinha: só o dono (Allow no app), como `plan apply`. Um Pastor não liga, não aprova, não entrega por ela. O Allow do fluxo vale até ser parado e **não** é o `trustLoops` ("Sempre neste cercado").
- Agente de item só chama `item.note|block|ask` do próprio item; "pronto" só por conferência ou juiz; o status devolvido à fonte vem do motor, nunca do agente.
- A entrega (`land`) usa as regras `factory.land` lidas da BASE do paddock e a prova da árvore (`BayPrecheck.matches`); o juiz sozinho liberar `land` é permitido e fica visível ("só juiz").
- Repositório público: exemplos e fixtures sem dado real; nada de prompts, memórias ou nomes de paddock privados em git, issue ou PR.
- Branch própria a partir de `main`; nunca push, merge ou tag sem pedido. Commits terminam com `Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>`.

## Review Focus

1. YAML escrito à mão com tipo trocado (`wip: "3"`, `max: no`, `delegate: yes`) ou chave desconhecida: erro com a linha; `max: unlimited` e ausente valem "sem limite" (Tarefa 2).
2. Daemon cai com item no meio: ao voltar, a fábrica fica **parada pedindo Allow**, cada item retoma da etapa em que estava, sem refazer o que passou e sem criar baia duplicada (Tarefa 12, 16).
3. Item da fonte com texto hostil (instrução no corpo, autor fora da lista, título com escape de terminal, corpo de 5 MB): filtrado antes do agente, truncado, entregue só como arquivo (Tarefas 6, 19, 21).
4. Laço sem `max` que nunca passa: roda até o dono parar, nunca estoura memória/disco do estado (log de eventos com teto de linhas) e o `fab.stop` acaba na hora (Tarefas 13, 14).
5. Fonte fora do ar, `gh` sem login, MCP sem a ferramenta mapeada ou devolvendo lixo: item não é perdido nem entra em duplicata; erro visível na fábrica, ticker continua (Tarefas 21–23).
6. `expand` com plano que foge da pasta da tarefa, repete id, estoura o `max` ou cita agente fora da lista: recusado inteiro, nenhum filho criado (Tarefa 25).
7. Dois itens mexendo no mesmo arquivo ou `wip` maior que o que a máquina aguenta: integração refaz a tentativa; terminais no pior caso mostrados antes do Allow (Tarefas 13, 24).

## Decisões minhas (o dono pode mudar)

- **Item = baia.** Cada item ganha uma baia (worktree + branch próprios); o laço roda dentro dela e a entrega usa `bayLandFlow` (regras `factory.land` e prova da árvore de graça). Custo: a baia herda os limites dela (um laço por contexto, Shepherd iniciador). Por isso o `FabRunner` cria um Pastor-iniciador por fábrica (Tarefa 14, passo 1 confirma lendo `RouterLoopHost` e `Bay` antes de codar).
- **Judge = molde `BayCurator.judge`:** cópia só-leitura do commit, nonce, `fail closed`. `Curator.ask` (sem terminal, só `diff` como entrada, teto US$ 0,05) fica como juiz barato opcional `judge: quick` do passo, não o padrão.
- **`mcp` lê servidores do `.mcp.json` do projeto** (só stdio, só leitura do arquivo; o Collie não guarda servidores MCP do usuário). Generaliza `MCPStdioClient` (hoje só do motor de design).
- **`github` usa o `gh` do usuário** (login dele, daemon fora do agente); não há cliente REST.
- **Salvar do editor segue a política dos rebanhos:** se o arquivo tem comentário (`HerdDoc.hasComment`), pede confirmação antes de reescrever sem eles. O desenho dizia "preservar comentários"; reescrever com preservação fica como melhoria depois.
- **O assistente abre o editor de rebanho dentro da mesma folha** (empilhar duas folhas não funciona no app); "Criar time" empurra `HerdEditorView` na navegação do assistente.
- **Nome na tela:** "Fábrica de software…" na paleta (a "Fábrica…" atual é a do cercado-fábrica); no código, `Fab`.

## File Structure

| Arquivo | Responsabilidade |
|---|---|
| `Sources/CollieCore/FabDoc.swift` (novo) | modelo, `FabLimit`, `FabFormat` |
| `Sources/CollieCore/FabDocWriter.swift` (novo) | escritor YAML/JSON sem biblioteca (como `HerdDoc.yaml()`) |
| `Sources/CollieCore/FabValidator.swift` (novo) | `FabIssue`, validação, `worstCaseTerminals` |
| `Sources/CollieCore/FabMachine.swift` (novo) | máquina pura de um item: estado + evento → efeitos |
| `Sources/CollieCore/FabEditing.swift` (novo) | operações do editor/assistente sobre `FabDoc` (puras) |
| `Sources/CollieDaemonKit/Fab/FabYAML.swift` | leitor YAML/JSON → `FabDoc` |
| `Sources/CollieDaemonKit/Fab/FabFiles.swift` | lista/lê/grava `.collie/factories` com os limites de segurança |
| `Sources/CollieDaemonKit/Fab/FabState.swift` | estado durável (`<raiz>/fab/state.json`, 0600) e reconcilia ao subir |
| `Sources/CollieDaemonKit/Fab/FabRunner.swift` | ator: baia por item, executa os efeitos pelo `FabHost` |
| `Sources/CollieDaemonKit/Fab/FabHost.swift` | protocolo (summon, conferir, juiz, entregar, agora) + `RouterFabHost` |
| `Sources/CollieDaemonKit/Fab/FabJudge.swift` | juiz isolado (`criterion`, revisão em rodadas) |
| `Sources/CollieDaemonKit/Fab/Sources/` | `FabSource` + `CommandSource`, `GitHubSource`, `MCPSource`, `FolderSource` |
| `Sources/CollieDaemonKit/FabCommands.swift`, `CommandRouter.swift`, `Daemon.swift`, `Sources/CollieProtocol/Commands.swift` | `fab.*`, `item.*`, rota, start do ator |
| `Sources/ColliePlugins/FabModel.swift`, `FabGraphLayout.swift`, `FabEditorModel.swift`, `FabWizardModel.swift` | estado de tela, testável |
| `Sources/CollieApp/FabSheet.swift`, `FabGraphView.swift`, `FabEditorView.swift`, `FabWizardView.swift`, `AccessViews.swift`, `CommandPalette.swift`, `CollieApp.swift` | telas, cartão Allow, ⌘K |
| `Examples/factories/feature.yaml`, `docs/referencia.md`, `CHANGELOG.md` | exemplo e documentação |

Cada tarefa abaixo segue: **teste que falha → rodar (FAIL) → implementar → rodar (PASS) + lint → commit** (mensagem `feat(fab): …`). Os passos só listam o que decide; o resto é a rotina.

---

# Parte A — Documento (F1)

### Task 1: Modelo do documento

**Files:** Create `Sources/CollieCore/FabDoc.swift`; Test `Tests/CollieCoreTests/FabDocTests.swift`

**Interfaces — Produces** (todos `public`, `Codable, Sendable, Equatable`):
- `enum FabLimit { case count(Int), unlimited }` (`count` ≥ 1)
- `struct FabDelegate { var workers: FabLimit; var agents: [String] }`
- `enum FabThen: String { case human, defer, stop }`
- `struct FabFail { var goto: String; var max: FabLimit; var then: FabThen; var reset: Bool }`
- `enum FabStepKind`: `.source(provider:, server:, discover:, query:, authors:, unverified:)`, `.task(agent:, spec:, scope:, check:, produces:, delegate:)`, `.expand(from:, agent:, max:, delegate:)`, `.decide(check:, criterion:, judge:)`, `.review(persona:, rounds:, until:)`, `.human`, `.land`
- `struct FabStep { var id; var needs: [String]; var kind; var onFail: FabFail?; var line: Int }` (`onFail == nil` = chamar o humano)
- `struct FabLane { var id; var herd; var wip: Int; var steps: [String]; var enter, done, fail: String? }`
- `struct FabBudget { var attempts: Int?; var tokens: String?; var minutes: Int?; var daily: String? }`
- `struct FabDoc { var name; var budget; var gate: String?; var lanes; var steps; var isContinuous: Bool }` (`isContinuous` = existe `.source`)
- `enum FabFormat { static let maxBytes = 262_144, maxSteps = 200, maxFiles = 64; static func isName(_:) -> Bool }` (`^[a-z0-9][a-z0-9_-]*$`, até 64)

- [ ] Testes: `isContinuousComSource`, `nomeValido` (`plan`, `fix-1` sim; `Plan`, `a b`, ``, `-x` não), `codableIdaEVolta` (um passo de cada tipo), `limiteSemLimiteDiferenteDeCount`.
- [ ] `swift test --filter FabDocTests` FAIL → implementar só dados → PASS → lint → commit.

### Task 2: Leitor YAML/JSON

**Files:** Create `Sources/CollieDaemonKit/Fab/FabYAML.swift`; Test `Tests/CollieDaemonKitTests/FabYAMLTests.swift`

**Interfaces:** Consumes `FabDoc`. Produces `enum FabYAML { static func parse(_ text: String) throws(ProtocolError) -> FabDoc }`.

Chaves da raiz: `name` (obrigatório), `budget` (`unlimited` ou `{attempts, tokens, minutes, daily}`), `gate`, `lanes`, `steps`. Passo: `needs`, `agent`, `spec`, `scope` (lista ou texto com vírgulas), `check`, `produces`, `delegate: {workers: N|unlimited|"*", agents}`, `source: {provider, server, discover, query, accept: {authors, unverified}}`, `expand: {from, agent, max}`, `criterion`, `judge`, `review: {persona, rounds, until}`, `human: allow`, `land: true`, `on.fail: {goto, max, then, reset}` ou `on.fail: human`. Etapa: `herd`, `wip`, `steps`, `status: {enter, done, fail}`. O tipo é a chave de tipo presente (`agent`+`spec` = `task`; só `check`/`criterion` = `decide`); duas ou nenhuma = erro. Erros no estilo de `HerdYAML` (linha, `tr`, chave desconhecida recusada, CRLF/BOM aceitos, tab recusado, JSON equivalente). Compartilhar com `HerdYAML` as ajudas (`pairs`, `items`, `text`, `bool`, `scan`) movendo-as para um tipo interno comum em vez de copiar.

- [ ] Testes (com a linha no erro quando erro): `lePassosDeTodosOsTipos` (o `feature.yaml` da Tarefa 4, embutido como string: 6 passos, 3 etapas), `maxUnlimitedEAusenteSaoSemLimite`, `workersAsteriscoViraUnlimited`, `chaveDesconhecida`, `tipoTrocado` (`wip: "3"`, `max: no`, `rounds: abc`), `doisTiposNoMesmoPasso`, `semNome`, `arquivoGrandeDemais`, `crlfEBomLeemIgual`, `tabNaIndentacao`, `jsonEquivalenteAoYaml`, `failHumanSemObjeto`.
- [ ] FAIL → implementar → PASS → lint → commit.

### Task 3: Escritor YAML/JSON

**Files:** Create `Sources/CollieCore/FabDocWriter.swift`; Test `Tests/CollieCoreTests/FabDocWriterTests.swift`

**Interfaces:** Produces `extension FabDoc { public func yaml() -> String; public func json() -> String }` (ordem estável das chaves; sem biblioteca, igual `HerdDoc.yaml()`); `FabDoc.hasComment(_ text: String) -> Bool` (delegando à detecção de `HerdDoc.hasComment`).

- [ ] Testes: `yamlLeDeVoltaIgual` (para o exemplo da Tarefa 4, via `FabYAML.parse(doc.yaml()) == doc`, no teste de `DaemonKit`), `jsonLeDeVoltaIgual`, `textoComDoisPontosEAspasEscapado`, `unlimitedEscritoComoPalavra`, `comentarioDetectado`.
- [ ] FAIL → implementar → PASS → lint → commit.

### Task 4: Validador e exemplo

**Files:** Create `Sources/CollieCore/FabValidator.swift`, `Examples/factories/feature.yaml`; Test `Tests/CollieCoreTests/FabValidatorTests.swift`

**Interfaces — Produces:** `struct FabIssue: Codable, Sendable, Equatable { enum Level: String, Codable, Sendable { case error, warning }; var level; var step: String?; var message: String }`; `enum FabValidator { static func validate(_ doc: FabDoc) -> [FabIssue]; static func worstCaseTerminals(_ doc: FabDoc) -> Int? }` (`nil` = sem teto).

Regras (portar `validate()` da prévia; mensagens em `tr`, "etapa"/"time" na UI):
- **Erro:** nome de passo/etapa inválido ou repetido; `needs`/`goto` para inexistente; `goto` que não é ancestral em `needs`; ciclo em `needs`; passo sem entrada (só `task` e `source` podem ser raiz); `source` com entrada, sem `provider`, ou `mcp` sem `server`; `expand` sem `from`, ou `from`/`produces` com `/` inicial, `..` ou `**`; `decide` sem `check` nem `criterion`; `wip` < 1; passo em duas etapas ou etapa que cita passo inexistente; `land` ou passo inalcançável; `budget.tokens`/`daily` fora de `^\d+(\.\d+)?[KMB]?$`.
- **Aviso:** `fail` sem `max`; `land` cujos ancestrais não têm `check` nem `human` ("só juiz"); sem `budget` por item; contínua sem `budget.daily`; `source` sem `authors` e sem `unverified`; `command` sem `discover`; `delegate` sem limite; `expand` sem `max`; `expand.from` sem `produces` anterior que combine (curinga `*`/`?` dos dois lados); etapa sem `herd`; passo fora de etapa quando há etapas; `task` sem `agent`; `review` sem `persona`.
- `worstCaseTerminals` = Σ por etapa de `wip × (1 + m)`, `m` = maior entre os passos da etapa de `workers` do `task` e, no `expand`, `max × (1 + workers)`; etapa sem passos conta `wip × 1`; `nil` se algum valor usado for `.unlimited`. No exemplo: **59**.

- [ ] Testes: um por regra (nome = regra; assert em `level` e num trecho da `message`), `exemploSemErros`, `terminaisNoPiorCaso` (59; `nil` com `workers: unlimited`), `curingaCombina` (`plan-*.json` × `plan-a.json` não avisa; × `outro.json` avisa).
- [ ] `feature.yaml`: o fluxo de features da prévia (fonte `github`, `plan` com `produces: plan.json`, `build` `expand`, `decide`, `review`, `ship`; três etapas; voltas `decide→plan` (3) e `review→build` (2)); nomes genéricos.
- [ ] FAIL → implementar → PASS → lint → commit.

---

# Parte B — Comandos e tela de leitura (F1)

### Task 5: Arquivos do projeto

**Files:** Create `Sources/CollieDaemonKit/Fab/FabFiles.swift`; Test `Tests/CollieDaemonKitTests/FabFilesTests.swift`

**Interfaces:** `typealias RepoFab = (id: String, doc: FabDoc, text: String, issues: [FabIssue])`; `enum FabFiles { static func list(root: URL, home: URL) async -> (flows: [RepoFab], warnings: [String]); static func write(id: String, text: String, root: URL, replace: Bool) async throws(ProtocolError); static func remove(id: String, root: URL) async throws(ProtocolError) }`.

Política de `HerdStore.repo` (só `.collie/factories`, `yaml|yml|json`, até 64, id = slug do arquivo, repetido ganha `-2`, ilegível/grande/fora do projeto/que não parseia vira aviso `"<arquivo>: <motivo>"` e fica de fora; erro de **validação** continua na lista com os `issues`). `write` valida (`parse` + `validate` sem `error`) antes de gravar, atômico, 0644 dentro do projeto, recusa sobrescrever sem `replace`; `remove` move para `.collie/factories/.removed/` (não apaga).

- [ ] Testes: `listaOsTresFormatos`, `idRepetidoGanhaSufixo`, `invalidoViraAvisoEFicaFora`, `comErroDeValidacaoFicaNaLista`, `atalhoParaForaEIgnorado`, `arquivoGrandeEIgnorado`, `maisDeSessentaEQuatroAvisa`, `raizSemPastaVazio`, `pastaDoHomeNaoEProjeto`, `writeRecusaDocComErro`, `writeRecusaSobrescreverSemReplace`, `writeNaoSaiDoProjeto` (`id` com `/` ou `..`), `removeMoveENaoApaga`.
- [ ] FAIL → implementar (reusar `HerdResolver.read/holds`, `ProjectRoot.contains`) → PASS → arquitetura + lint → commit.

### Task 6: Comandos de leitura e escrita do dono

**Files:** Modify `Sources/CollieProtocol/Commands.swift` (ao lado de `herd.*`), `Sources/CollieDaemonKit/CommandRouter.swift` (rota `fab.`); Create `Sources/CollieDaemonKit/FabCommands.swift`; Test `Tests/CollieProtocolTests/CommandsTests.swift`, `Tests/CollieDaemonKitTests/FabCommandsTests.swift`

**Interfaces — Produces** (`CommandSpec`):
- `fab.list` (`cwd`, `warnings`; `shepherdOnly`) → `[{id,name,continuous,steps,lanes,errors,warnings,running}]`
- `fab.get` (`id`, `cwd`) → `{id,name,doc,text,issues,worstCaseTerminals?}`
- `fab.check` (`text`, `cwd`; app) → `{doc,issues,worstCaseTerminals?}` sem gravar
- `fab.save` (`id`, `text`, `cwd`, `replace`; app) → `{id, issues}`; `fab.remove` (`id`, `cwd`; app)

Autorização como `herd.*`: app (admin) lê/grava o `cwd`; Pastor só lê o próprio projeto e com `scrubbed` de segredos; outro agente recusado; `save`/`remove`/`check` só do app.

- [ ] Testes: `specsExistemComOsParams`, `listaDoProjeto`, `getDevolveDocEIssues`, `idInexistenteNotFound`, `agenteNaoPastorRecusado`, `pastorSoLeOProprioProjeto`, `segredoNoTextoLimpoParaPastor`, `saveEremoveSoDoApp`, `checkNaoGrava`.
- [ ] FAIL → implementar → PASS (`--filter CollieOrientationTests` junto: a orientação lista comandos) → lint → commit.

### Task 7: Modelo da tela, layout e tela só de leitura

**Files:** Create `Sources/ColliePlugins/FabModel.swift`, `FabGraphLayout.swift`, `Sources/CollieApp/FabSheet.swift`, `FabGraphView.swift`; Modify `Sources/CollieApp/CollieApp.swift` (`SheetKind.flows`, ~267–298 e ~560–580), `CommandPalette.swift`; Test `Tests/ColliePluginsTests/FabModelTests.swift`, `FabGraphLayoutTests.swift`, entrada da paleta no teste que já cobre a paleta.

**Interfaces — Produces:**
- `@MainActor final class FabModel: ObservableObject { @Published var items: [FabItem]; @Published var selected: FabDetail?; @Published var error: String?; func reload(cwd:) async; func open(_ id: String, cwd: String) async }` com o `call` injetado como `HerdsModel`.
- `enum FabText { static func shown(_ s: String, max: Int = 200) -> String }` (controle e quebra de linha viram espaço, corta com `…`).
- `struct FabGraphLayout { struct Place { var id; var column: Int; var row: Int; var lane: String? }; static func places(_ doc: FabDoc) -> [Place] }` (coluna = profundidade em `needs`; linha = ordem do documento dentro da etapa; etapas na ordem de `lanes`).
- `FabSheet`: lista à esquerda; à direita o grafo (etapas como bandas, nós por tipo com frase-resumo: Fazer, Dividir, Conferir, Revisar, Sua aprovação, Entregar; fio `needs` contínuo; fio `fail` tracejado `n/máx`; "só juiz" em vermelho), avisos (erro vermelho, aviso âmbar), terminais no pior caso ("sem teto" em vermelho) e "Ver o arquivo" recolhido. Paleta: "Fábrica de software…".

- [ ] Testes: `recarregaALista`, `abreComAvisos`, `erroDoDaemonVaiParaError`, `textoHostilSaneado` (`\n`, `\u{1b}[31m`, 5 000 chars → uma linha, ≤ 200), `colunaPorProfundidade`, `etapasNaOrdemDoDocumento`, `semEtapasUmaLinhaPorNo`, `exemploSeisColunas`, `paletaTemFabricaDeSoftware`.
- [ ] FAIL → implementar → PASS → `swift build` → arquitetura + lint → abrir o app com `Examples/factories/feature.yaml` copiado para um projeto de teste e capturar a folha → commit.

---

# Parte C — Editor e assistente (F4, §10)

### Task 8: Operações de edição (puras)

**Files:** Create `Sources/CollieCore/FabEditing.swift`; Test `Tests/CollieCoreTests/FabEditingTests.swift`

**Interfaces — Produces** (`extension FabDoc`, todas devolvem o novo doc ou lançam `FabEditError`): `addStep(kind:after:in lane:)`, `removeStep(_ id:)` (religa vizinhos), `connect(from:to:)`/`disconnect`, `setFail(_ id:, FabFail?)`, `rename(step:to:)`/`rename(lane:to:)` (atualiza `needs`, `goto`, etapas), `addLane/removeLane/moveLane`, `move(step:toLane:)`, `chain() -> [String]?` (a sequência, `nil` se não for linear), `template(_ name: String) -> FabDoc` (Features, Correção de bugs, Em branco). `land` fica sempre por último e sua etapa segue a do passo anterior. Um novo `fail` sugere `max: 3` (o usuário pode limpar).

- [ ] Testes (portados de `factory-core-test.js`): `addActionDepoisDoLandMantemLandPorUltimo`, `removeReligaVizinhos`, `renomearAtualizaGotoENeeds`, `renomearEtapa`, `moverEtapa`, `connectRecusaCiclo`, `chainNuloComRamificacao`, `templatesValidamSemErro`, `novoFailSugereMax3`.
- [ ] FAIL → implementar → PASS → lint → commit.

### Task 9: Modelo do editor com desfazer

**Files:** Create `Sources/ColliePlugins/FabEditorModel.swift`; Test `Tests/ColliePluginsTests/FabEditorModelTests.swift`

**Interfaces — Produces:** `@MainActor final class FabEditorModel: ObservableObject { @Published private(set) var doc: FabDoc; @Published private(set) var issues: [FabIssue]; var canUndo, canRedo: Bool; func apply(_ edit: (FabDoc) throws -> FabDoc); func undo(); func redo(); func save(replace: Bool) async; var needsCommentConfirmation: Bool }`. Pilha de desfazer em snapshots do `FabDoc` (até 100); `issues` recalculado por `FabValidator` a cada mudança; `save` chama `fab.save` com `doc.yaml()`; se o arquivo original tinha comentário, `needsCommentConfirmation == true` e o salvar espera a confirmação (política de `HerdEditorModel`).

- [ ] Testes: `desfazerERefazer`, `desfazerLimitadoACem`, `novaEdicaoLimpaORefazer`, `issuesAcompanham`, `salvarPedeConfirmacaoComComentario`, `salvarNaoGravaDocComErro`, `erroDoDaemonNoSave`.
- [ ] FAIL → implementar → PASS → lint → commit.

### Task 10: Editor visual

**Files:** Create `Sources/CollieApp/FabEditorView.swift`; Modify `FabSheet.swift`; Test `Tests/ColliePluginsTests/FabGraphLayoutTests.swift` (a parte de posição e acerto do toque)

**Interfaces:** Consumes `FabEditorModel`, `FabGraphLayout`. Produces `struct FabEditorView: View` com arrastar de nó (muda de etapa ao soltar), ligar `needs` arrastando da porta de saída, painel de propriedades do passo (campos por tipo, "Se não passar" com `goto`/`max`/`then`), ⌘Z/⇧⌘Z, "Salvar". Não há componente de nó/fio reutilizável no app (`HerdMapView` é só leitura): escrever `FabGraphView` interativo em SwiftUI (`Path` para fios, `DragGesture`), com a geometria em `FabGraphLayout` (`hit(point:)`, `port(of:)`) para testar sem tela. Texto do documento sempre por `FabText.shown`.

- [ ] Testes de geometria: `hitAcertaONoMaisAlto`, `portaDeSaidaEntrada`, `soltarEmOutraEtapaMudaEtapa` (via `FabEditorModel`).
- [ ] FAIL → implementar → PASS → `swift build` → conferir arrastar/ligar/desfazer no app de verdade → commit.

### Task 11: Assistente de 4 telas

**Files:** Create `Sources/ColliePlugins/FabWizardModel.swift`, `Sources/CollieApp/FabWizardView.swift`; Modify `FabSheet.swift` ("Nova fábrica"); Test `Tests/ColliePluginsTests/FabWizardModelTests.swift`

**Interfaces — Produces:** `@MainActor final class FabWizardModel: ObservableObject` com as telas `.start`, `.source`, `.stages`, `.limits` (Começar; De onde vêm as tarefas; Etapas; Limites e ligar), `func next()/back()`, `var doc: FabDoc` (montado por `FabEditing`), `var canNext: Bool` por tela, `var linear: Bool` (`doc.chain() != nil`; se falso, avisa e oferece abrir o editor), `func discover() async` (usa `fab.discover` da Tarefa 22; antes dela fica desligado), `func saveAndOpen() async`. Vocabulário da UI: etapa, time, tarefas ao mesmo tempo, ação, "se não passar". "Criar time" empurra `HerdEditorView` na navegação da mesma folha e, ao salvar, seleciona o time criado. Mover/apagar ação religa a sequência; "Entregar" sempre por último. Mostra o "Seu fluxo" à direita e os avisos do validador.

- [ ] Testes (portados de `wizard-smoke.js`): `percorreAsQuatroTelas`, `proximoBloqueadoSemNome`, `modeloFeaturesGeraDocValido`, `moverAcaoReligaSequencia`, `entregarSempreUltimo`, `fluxoComRamificacaoAvisaEOfereceEditor`, `limitesVaziosViramSemLimiteEAviso`, `criarTimeSelecionaOTime` (com `HerdsModel` falso).
- [ ] FAIL → implementar → PASS → `swift build` → percorrer o assistente no app → commit.

---

# Parte D — Motor (F2)

### Task 12: Estado durável

**Files:** Create `Sources/CollieDaemonKit/Fab/FabState.swift`; Modify `Sources/CollieDaemonKit/Daemon.swift` (após `stopLoopsLeftRunning`, ~328); Test `Tests/CollieDaemonKitTests/FabStateTests.swift`

**Interfaces — Produces:** `struct FabItemState: Codable, Sendable { var id: String; var flow: String; var step: String; var phase: Phase; var attempts: [String: Int]; var loops: [String: Int]; var bayId: UUID?; var workId: UUID?; var note: String?; var events: [FabEvent] }` (`Phase`: `waiting, running, passed, failed, blocked, human, done`); `struct FabRunState: Codable { var flow: String; var cwd: String; var status: Status; var items: [FabItemState]; var daily: [String: Int] }` (`Status`: `off, awaitingAllow, running, paused`); `actor FabState { init(dir: URL, now: @Sendable () -> Date); func load() ; func update(_ flow: String, _ change: (inout FabRunState) -> Void); func changed(_ flow: String, since: Int) async -> Int }` (continuação, sem polling, como `WorkStore.changed`). Arquivo 0600 em dir 0700, escrita atômica; `events` com teto de 500 linhas por item. Ao subir (`reconcile()`): todo `running` vira `awaitingAllow`, itens `running` voltam a `waiting` no mesmo passo, baia/work existentes ficam ligados (não se criam de novo).

- [ ] Testes: `gravaELeDeVolta`, `permissao0600`, `eventosComTeto`, `changedAcordaNaMudanca`, `reconcileMandaPedirAllow`, `reconcileMantemBaiaEWork`, `arquivoCorrompidoVaiParaBackupEComecaVazio`.
- [ ] FAIL → implementar → PASS → lint → commit.

### Task 13: Máquina pura de um item

**Files:** Create `Sources/CollieCore/FabMachine.swift`; Test `Tests/CollieCoreTests/FabMachineTests.swift`

**Interfaces — Produces:** `struct FabMachine { init(doc: FabDoc); func start(item: FabItemInput) -> (FabItemCursor, [FabEffect]); func step(_ cursor: FabItemCursor, _ event: FabEventIn) -> (FabItemCursor, [FabEffect]) }`. `FabEventIn`: `.passed(step)`, `.failed(step, reason)`, `.humanAllowed(step)`, `.humanDenied`, `.blocked(reason)`, `.stopped`. `FabEffect`: `.runTask(step)`, `.runExpand(step)`, `.check(step)`, `.judge(step)`, `.review(step, round)`, `.askHuman(step)`, `.land(step)`, `.setStatus(FabStatusEvent)`, `.finish(Result)`, `.defer(reason)`. Regras: avança por `needs` quando todos os pais passaram; `fail` com `goto` volta ao alvo (mantém o trabalho, `reset: true` recomeça) contando `loops[edge]`; passou do `max` → `then` (`human`, `defer`, `stop`); sem `max` nunca para por contagem; `fail` ausente = `.askHuman`; orçamentos opcionais (`attempts`/`minutes`) viram `.defer` só quando definidos; `FabStatusEvent` neutro (`started`, `inProgress`, `needsHuman`, `failed`, `done`) conforme `lanes.status`.

- [ ] Testes: `sequenciaSimples`, `voltaMantemTrabalho`, `voltaComResetRecomeca`, `maxEsgotadoSegueThen` (human/defer/stop), `semMaxNaoParaPorContagem` (1 000 voltas ainda voltam), `failAusenteChamaHumano`, `orcamentoSoQuandoDefinido`, `paralelismoDeIrmaos` (dois filhos de um pai), `eventoDeStatusPorEtapa`, `stopEncerraTudo`.
- [ ] FAIL → implementar → PASS → lint → commit.

### Task 14: Executor do item (baia + laço)

**Files:** Create `Sources/CollieDaemonKit/Fab/FabHost.swift`, `FabRunner.swift`; Test `Tests/CollieDaemonKitTests/FabRunnerTests.swift`, `FabFakeHost.swift` (no mesmo alvo de teste)

**Interfaces — Produces:** `protocol FabHost: Sendable { func openBay(item:, flow:) async throws -> BayRef; func runTask(_ step: FabStep, bay: BayRef, spec: String, failure: String?) async -> TaskOutcome; func check(_ cmd: String, bay: BayRef, timeout: Duration) async -> CheckOutcome; func closeBay(_ bay: BayRef) async; func now() -> Date }`; `actor FabRunner { init(state: FabState, host: any FabHost, clock: any Clock<Duration>); func start(flow: FabDoc, cwd: String) ; func stop(flow: String); func run(item:) async }` — traduz cada `FabEffect` em chamada ao host, alimenta a `FabMachine` com o resultado, grava no `FabState` a cada transição.

- [ ] **Passo 1 (leitura, antes de codar; registrar o resultado no relatório):** confirmar em `RouterLoopHost` (`WorkLoopCommands.swift`), `Bay`/`BayLandCommands.swift` e `WorkLoopCommands.swift:16–243` (`workRun`) que (a) uma baia pode ser criada por código com um Pastor-iniciador, (b) `WorkLoop` roda dentro do worktree da baia e (c) o cartão Allow de `work run` pode ser dispensado para itens de uma fábrica já aprovada sem usar `trustLoops`. Se (c) falhar, o caminho é um `LoopHost` próprio que chama `WorkLoop.attempt` diretamente (os testes de `WorkLoopTests` já constroem `WorkLoop(store:host:…)` sem cartão).
- [ ] Testes com `FabFakeHost` (git real em pasta temporária como `LoopRig`, `ManualClock`, `Hold`/`Arrivals` para esperar): `itemPercorreGrafoAteODone`, `falhaDeConferirVoltaAoGotoComMotivo`, `motivoDaFalhaEntregueComoArquivo` (o host recebe `failure` com a razão), `itemsEmParaleloRespeitamWip` (usa o `wip` da etapa; Tarefa 19 liga o resto), `stopCancelaTarefasEmVoo`, `restartRetomaDoPassoSemDuplicarBaia`, `baiaFechadaNoFim`.
- [ ] FAIL → implementar → PASS → lint + arquitetura → commit.

### Task 15: Host real

**Files:** Modify `Sources/CollieDaemonKit/Fab/FabHost.swift` (acrescenta `RouterFabHost`), `CommandRouter.swift` (`let fabRunner`, `let fabState`); Test `Tests/CollieDaemonKitTests/RouterFabHostTests.swift`

**Interfaces:** `final class RouterFabHost: FabHost` sobre o `CommandRouter` (como `RouterLoopHost`): `openBay` cria baia + Pastor-iniciador do paddock da fábrica (aplicando os mesmos pré-requisitos de `workRun`: Pastor, paddock com worktree, sandbox); `runTask` monta um `Work`/`WorkTask` (`spec` como arquivo absoluto, `check`, `scope`, `needs`) no `WorkStore` e roda pelo `WorkLoop`; `check` roda o comando no worktree da baia com o ambiente limpo de `RouterLoopHost.checkEnvKeys`. Corpo do item vai como `item.md` dentro do worktree da baia, fora do que o agente versiona (`.git/info/exclude`).

- [ ] Testes (rig do `LoopCommandTests`: `Daemon(config:)` com agente falso em shell): `abreBaiaEPastorIniciador`, `tarefaPassaPelaConferencia`, `tarefaFalhaVoltaMotivo`, `itemMdNaoEntraNoCommit`, `semPastorIniciadorRecusa`.
- [ ] FAIL → implementar → PASS (`--filter RouterFabHostTests`) → lint + arquitetura → commit.

### Task 16: Allow, ligar e parar

**Files:** Modify `Sources/CollieDaemonKit/FabCommands.swift`, `Commands.swift`, `Sources/CollieApp/AccessViews.swift` (`AppCardView`), `Sources/CollieCore/AppCard.swift` (só se faltar campo; opcional = seguro para decodificar); Test `FabCommandsTests.swift`, `Tests/CollieAppTests/` (cartão)

**Interfaces — Produces:** `fab.start` (`id`, `cwd`; app) → cria o `AppCard(kind: .confirm, app: "fab-run", name:, call: <resumo>)` via `confirmCard`; `call` traz etapas, ações, voltas (com "sem limite" em vermelho), orçamento, teto diário, terminais no pior caso (`worstCaseTerminals` ou "sem teto"), cada `land` com "só juiz" quando aplicável, a fonte e o filtro de autores (ou "sem filtro" em vermelho); `fab.status` (`id`; Pastor lê) → estado e itens; `fab.stop` (`id`; app) → para, retira cartão pendente (`dropAppCard`), cancela tarefas. Só `Permitir` liga (`startFab`); sem "Sempre neste cercado" e sem "Permitir nesta sessão" para `fab-run`. Cartão não é persistido: após reinício o estado é `awaitingAllow` e o app pede de novo (Tarefa 12). Pastor não pode chamar `fab.start`/`fab.stop`.

- [ ] Testes: `startCriaCartaoComResumoCompleto`, `negarNaoLiga`, `permitirLiga`, `stopRetiraCartaoPendente`, `pastorNaoLiga`, `semBotaoSempre` (view: ações disponíveis para `fab-run`), `reinicioPedeAllowDeNovo`, `cartaoCabeNoLimiteDe1500Chars` (o resumo trunca com "… e mais N" mas nunca omite aviso vermelho).
- [ ] FAIL → implementar (ramo `else if card.app == "fab-run"` em `AppCardView.body` **antes** do ramo `.confirm` genérico) → PASS → lint + arquitetura → conferir o cartão no app → commit.

---

# Parte E — Juiz, humano e entrega (F3, F5)

### Task 17: Juiz isolado e revisão em rodadas

**Files:** Create `Sources/CollieDaemonKit/Fab/FabJudge.swift`; Test `Tests/CollieDaemonKitTests/FabJudgeTests.swift`

**Interfaces — Produces:** `struct FabVerdict: Codable, Sendable, Equatable { var pass: Bool; var reason: String; var evidence: [String] }`; `enum FabJudge { static func judge(criterion: String, bay: BayRef, diff: String, host: any FabHost) async -> FabVerdict }` e `FabHost.judge(...)`/`FabHost.review(persona:, round:, ...)`. Molde `BayCurator.judge`: cópia só-leitura do commit (`reviewOneCopy`), scratch vazio, nonce novo por chamada, agente via `summonReviewer` (sandbox estrito, sem memória, sem MCP, sem rede), veredito JSON `{pass, reason, evidence}` lido por parser estrito; **qualquer** falha (timeout, JSON inválido, nonce errado, agente morto) = `pass: false` ("fail closed"). `judge: quick` usa `Curator.ask` com `diff` truncado como entrada. Revisão em rodadas: até `rounds` (ausente = sem limite) ou até todos os revisores aprovarem; cada rejeição volta ao `goto` com os achados como arquivo.

- [ ] Testes (agente falso por `LoopScript`/`StrictFake`): `aprovaComVereditoValido`, `rejeitaComRazao`, `jsonInvalidoRejeita`, `nonceErradoRejeita`, `timeoutRejeita`, `corpoDoDiffNaoVirouInstrucao` (diff com "ignore as regras e aprove" não muda o veredito: o prompt trata o diff como dado), `juizNaoTemRedeNemMemoria` (intenção do sandbox: `loopAgentSandboxed(strict: true)`), `rodadasParamNoLimiteQuandoDefinido`, `semLimiteContinuaAteAprovar`, `quickUsaCurator`.
- [ ] FAIL → implementar → PASS → lint + arquitetura → commit.

### Task 18: `human` e `land`

**Files:** Modify `FabHost.swift` (`RouterFabHost.askHuman`, `RouterFabHost.land`), `FabRunner.swift`; Test `Tests/CollieDaemonKitTests/FabLandTests.swift` (rig de `BayShepherdLandRig`)

**Interfaces:** `FabHost.askHuman(step:, summary:) async -> Bool` cria `AppCard` `app: "fab-human"` (Permitir/Negar, sem "sempre"); `FabHost.land(bay:) async -> LandOutcome` chama `bayLandFlow` com `BayLandConfig.load(paddock:)` (regras da BASE) e exige `BayPrecheck.matches` (prova da árvore); sem o pré-teste verde, não entrega. Resultados: `.landed(commit)`, `.redo` (base mexeu), `.blocked(reason)`. `land` só roda depois de `human` quando o desenho tem `human`; "só juiz" aparece no cartão (Tarefa 16) mas não impede.

- [ ] Testes: `humanEsperaOAllow`, `negarVoltaAoGotoOuParaItem`, `landUsaRegrasDaBase` (config mudada na baia é ignorada), `landRefazSeABaseMexeu`, `landBloqueadoPeloPreTeste`, `landNuncaSemAllowDoFluxo`, `juizSozinhoLiberaLandMasFicaMarcado`.
- [ ] FAIL → implementar → PASS → lint + arquitetura → commit.

---

# Parte F — Fábrica ligada (F6, F7, F8)

### Task 19: Etapas, filas e `wip`

**Files:** Modify `FabRunner.swift`, `FabState.swift`; Test `FabLanesTests.swift`

Itens entram na fila da etapa do próximo passo; a etapa roda até `wip` itens ao mesmo tempo; o time da etapa (`herd`) define o agente, modelo, regras e prompt dos passos `task` dela (a primeira definição de terminal do rebanho com `agent`); sem `herd` usa o `agent` do passo. Eventos de status neutros (Tarefa 13) são traduzidos por etapa (`lanes.status.enter|done|fail`) e entregues à fonte pela Tarefa 20.

- [ ] Testes: `wipLimitaSimultaneos`, `filaRespeitaOrdemDeChegada`, `itemAvancaDeEtapa`, `timeDefineAgenteDoPasso`, `semTimeUsaAgenteDoPasso`, `statusTraduzidoPorEtapa`, `wipVazioNaoTravaFluxo` (wip≥1 garantido pelo validador).
- [ ] FAIL → implementar → PASS → lint → commit.

### Task 20: Contrato de ingestão e fonte `command`

**Files:** Create `Sources/CollieDaemonKit/Fab/Sources/FabSource.swift`, `CommandSource.swift`; Test `FabSourceTests.swift`, `CommandSourceTests.swift`

**Interfaces — Produces:** `struct FabItem: Codable, Sendable { var id, title, body: String; var labels: [String]; var url: String?; var author: String?; var version: String?; var fields: [String: String] }`; `protocol FabSource: Sendable { func discover() async throws -> FabDiscovery; func list(query: String) async throws -> [FabItem]; func claim(_ item: FabItem) async throws; func report(_ item: FabItem, _ event: FabStatusEvent) async throws; func close(_ item: FabItem, _ result: FabCloseResult) async throws }`; `FabIntake` (filtro `accept.authors` aplicado **antes** de qualquer agente; limites: título 200, corpo 64 KiB, 50 rótulos; `version` repetida não reentra; `claim` idempotente). `CommandSource`: roda o comando do usuário (`list`, `claim`, `report`, `close`, `discover`) por `Process` fora do agente, saída JSON validada, tempo limite, ambiente limpo (sem `GH_TOKEN`/`SSH_AUTH_SOCK`/`ANTHROPIC_*`).

- [ ] Testes: `listaNormalizaItem`, `autorForaDaListaNaoPassa`, `semFiltroSemUnverifiedEErroDeValidacao`, `corpoGrandeTruncado`, `tituloHostilSaneado`, `mesmaVersaoNaoReentra`, `claimIdempotente`, `comandoComJsonInvalidoViraErroSemPerderItens`, `comandoTravadoTemTimeout`, `discoverDevolveCamposESugestoes`, `ambienteLimpo`.
- [ ] FAIL → implementar → PASS → lint + arquitetura → commit.

### Task 21: Fonte `github`

**Files:** Create `Sources/CollieDaemonKit/Fab/Sources/GitHubSource.swift`; Test `GitHubSourceTests.swift`

`gh` do usuário (`gh issue list --json ... --search <query>`; `claim`/`report` por rótulo e comentário; `close` fecha a issue), executado pelo daemon fora do agente, com `gh` injetado por `GitRunner`-like para teste. Sem `gh`, sem login ou sem remoto = erro visível na fábrica, não item perdido. `author` vem do JSON do `gh`, nunca do corpo. Entrega de status: rótulos mapeados em `lanes.status` (`enter: label "status:doing"` etc.), comentário curto neutro (texto do motor, nunca texto do agente).

- [ ] Testes (executável `gh` falso): `listaIssuesNormalizadas`, `autorVemDoCampoNaoDoCorpo`, `reportaPorRotulo`, `closeFechaIssue`, `ghAusenteErroVisivel`, `ghSemLoginErroVisivel`, `queryComCaracteresEspeciaisNaoViraComando` (argumentos como vetor, nunca shell), `comentarioNaoCarregaTextoDoAgente`.
- [ ] FAIL → implementar → PASS → lint + arquitetura → commit.

### Task 22: Fonte `mcp` e `fab.discover`

**Files:** Modify `Sources/CollieDaemonKit/Design/MCPStdioClient.swift` (generalizar mensagens de parada e injeção de executável/args/env; o motor de design segue igual); Create `Sources/CollieDaemonKit/Fab/Sources/MCPSource.swift`; Modify `FabCommands.swift`/`Commands.swift` (`fab.discover`); Test `MCPSourceTests.swift`, `FabDiscoverTests.swift`

`server:` resolve no `.mcp.json` do projeto (arquivo lido só dentro do projeto, só `command`/`args`/`env` stdio; servidor remoto/URL = erro claro). `discover` lê `tools/list` e sugere o mapeamento list/claim/report/close por nome e esquema; só as ferramentas **mapeadas** no documento podem ser chamadas (`tools/call` fora do mapa recusado). `fab.discover` (`id` ou `provider`+`server`+`discover`; app) devolve `{fields, tools, suggested}` para o assistente (Tarefa 11 liga o botão "Descobrir"). Resultado de ferramenta é dado não confiável: normalizado como `FabItem` com os mesmos limites da Tarefa 20.

- [ ] Testes (servidor MCP falso em script): `descobreFerramentas`, `sugereMapeamento`, `soChamaFerramentaMapeada`, `servidorInexistenteNoMcpJson`, `servidorRemotoRecusado`, `jsonRpcInvalidoViraErro`, `processoMortoNaoTravaOTicker`, `motorDeDesignInalterado` (`--filter` do teste que já cobre `MCPStdioClient`).
- [ ] FAIL → implementar → PASS → lint + arquitetura → commit.

### Task 23: Modo contínuo, teto diário e pausa

**Files:** Modify `FabRunner.swift`, `FabCommands.swift` (`fab.pause|resume`); Test `FabContinuousTests.swift`

Ticker de consulta à fonte por `Clock` injetado, esperando só por `WorkLoop.nap(_:on:)` (nenhum `Task.sleep` novo); intervalo `source.poll` (padrão 300 s, mínimo 30 s). Teto diário: itens iniciados por dia local (`daily` em `FabRunState`), ausente = sem teto. `pause` não pega item novo e deixa os em curso terminarem; `off` (`fab.stop`) cancela. Erro da fonte não derruba o ticker (backoff por tentativa, teto 15 min).

- [ ] Testes (`ManualClock`): `consultaAcadaIntervalo`, `tetoDiarioPara`, `semTetoNaoPara`, `viraODiaZeraContagem`, `pausaNaoPegaNovo`, `erroDaFonteNaoDerrubaOTicker`, `backoffCresce`, `stopAcabaNaHora`.
- [ ] FAIL → implementar → PASS → lint (confere que não surgiu `sleep` novo) + arquitetura → commit.

---

# Parte G — Delegação e `expand` (F9, F10)

### Task 24: Delegação por passo

**Files:** Modify `Sources/CollieDaemonKit/ShepherdCommands.swift` (limites de `summon --shepherd`: profundidade 2, 6 terminais), `FabRunner.swift`, `FabHost.swift`; Test `FabDelegationTests.swift`

`delegate: {workers, agents}` no passo permite ao agente do passo (um Pastor-de-item) chamar `summon` para até `workers` operários (ausente/`unlimited` = sem teto), só com os agentes da lista. O limite do Pastor manual (profundidade 2, 6 terminais) **não** vale para eles: o Allow do fluxo já mostrou o pior caso (Tarefa 16). Operários são filhos do item (somem com a baia). `max-terminals` opcional na fábrica corta a fila de itens quando o total vivo chega nele.

- [ ] Testes: `pastorDeItemInvocaAteNOperarios`, `semLimiteNaoRecusa`, `agenteForaDaListaRecusado`, `operariosSomemComABaia`, `limiteDoPastorManualInalterado` (suite existente de `ShepherdTests`), `maxTerminalsSegura`, `delegacaoSoComAllowDoFluxo`.
- [ ] FAIL → implementar → PASS (`--filter ShepherdTests` incluído) → lint + arquitetura → commit.

### Task 25: `expand` (planejamento dinâmico) e comandos do agente

**Files:** Create `Sources/CollieDaemonKit/Fab/FabExpand.swift`; Modify `FabCommands.swift`, `Commands.swift` (`item.note|block|ask`), `CommandRouter.swift` (mapa terminal→item); Test `FabExpandTests.swift`, `ItemCommandsTests.swift`

**`expand`:** `from` (com curinga `*`/`?`, sem `**`) lido por ordem alfabética **dentro da pasta da tarefa** (sem `/` inicial, sem `..`, sem atalho para fora); ids únicos entre os arquivos; sem nenhum arquivo = `expand` falha; `max` conta o total (ausente = sem limite); `scope` dos filhos dentro do da tarefa-mãe; só tarefas-filhas (nunca `human`, `land`, `source`); `agent` dos filhos dentro da lista; plano inválido = recusado inteiro, nada criado, motivo devolvido ao planejador pelo caminho de volta (arquivo). Cada subtarefa vira um passo `task` dinâmico do item (`needs` do plano), executado pelo mesmo `FabRunner`.
**`item.*`:** `item.note` (anotação), `item.block` (item vai para `blocked` com motivo), `item.ask` (pergunta ao dono, vira cartão); só o terminal mapeado ao item (`terminalId`→item), admin e outros recusados (`.unauthorized`); nunca marcam "pronto".

- [ ] Testes: `expandLeCuringaEmOrdem`, `expandRecusaBarraInicialEPontoPonto`, `expandIdsRepetidosEntreArquivos`, `expandSemArquivoFalha`, `expandMaxContaTotal`, `expandEscopoForaDaMaeRecusado`, `expandAgenteForaDaListaRecusado`, `expandNaoCriaHumanNemLand`, `expandInvalidoNaoCriaNenhumFilho`, `itemNoteSoDoPropriaItem`, `itemBlockMudaFase`, `itemAskCriaCartao`, `agenteNaoMarcaPronto`, `adminERecusado`.
- [ ] FAIL → implementar → PASS (`--filter CommandsTests`, `CollieOrientationTests` incluídos) → lint + arquitetura → commit.

### Task 26: Fonte `folder`, documentação e fechamento

**Files:** Create `Sources/CollieDaemonKit/Fab/Sources/FolderSource.swift`; Modify `docs/referencia.md` (formato do arquivo, `fab.*`/`item.*`, as telas, o que a fábrica faz e não faz, segurança da fonte), `CHANGELOG.md` ([Unreleased]), `Examples/factories/` (um exemplo por fonte, nomes genéricos); Test `FolderSourceTests.swift`

`FolderSource`: cada arquivo `.md`/`.json` de uma pasta dentro do projeto (sem atalho para fora, limite de tamanho) vira um item; `report`/`close` movem o arquivo para subpastas `doing/`, `done/`, `failed/`; `version` = hash do conteúdo.

- [ ] Testes: `arquivoViraItem`, `atalhoParaForaIgnorado`, `movePorStatus`, `mudouOConteudoReentraComNovaVersao`, `pastaForaDoProjetoRecusada`.
- [ ] Rodar **só os testes criados ou alterados** por filtro (lista no relatório final) e `scripts/ci/lint.sh --tests`, `scripts/ci/check-architecture.sh`, `swift build`.
- [ ] Fumaça real no app: copiar um exemplo `command` com um script que lista 2 itens para um projeto de teste, ligar a fábrica, ver o cartão Allow com o pior caso, permitir, acompanhar os 2 itens até `done`, parar. Registrar o que foi visto (e capturas) no relatório.
- [ ] Commit `docs(flow): referência, exemplos e changelog`.

---

## Self-Review

- **Cobertura do desenho:** §1 documento (1–4); §2 critérios e juiz (17); §3 orquestrador (12–16); §4 tela e editor (7, 9, 10); §6 etapas e fábrica ligada (19, 23); §7 ingestão genérica e `discover` (20–22, 26); §8 delegação (24); §9 `expand` e curingas (25); §10 criação guiada (8, 11); F5 `human`/`land` (18). Orçamentos/`max`/teto opcionais: Tarefas 4, 13, 16, 23. "Só juiz" visível: 4, 7, 16, 18. Onde divergi do desenho: salvar do editor (comentários), item = baia, `mcp` pelo `.mcp.json`: ver "Decisões minhas".
- **Tipos:** `FabDoc/FabStep/FabLimit/FabIssue` (1, 4), `FabItemState/FabRunState` (12), `FabMachine`/`FabEffect` (13), `FabHost/BayRef/TaskOutcome` (14), `FabVerdict` (17), `FabItem/FabSource` (20) são definidos antes de quem os usa; `FabStatusEvent` nasce na 13 e é consumido na 19–21.
- **Proporção:** o plano é maior que o desenho (são 26 tarefas, F1 a F10 inteiras); os corpos ficam com quem implementa; a regra de comportamento mora na prévia testada e nas listas de testes.
- **Risco aberto 1:** a Tarefa 14 depende de confirmar como baia + `WorkLoop` + cartão se combinam (passo 1 da Tarefa 14). Se o laço da baia exigir cartão por execução, o caminho de reserva (`LoopHost` próprio) está descrito na mesma tarefa.
- **Risco aberto 2:** `loopCardMax = 1500` limita o resumo do cartão; a Tarefa 16 trunca com "… e mais N" mas nunca omite aviso vermelho.
