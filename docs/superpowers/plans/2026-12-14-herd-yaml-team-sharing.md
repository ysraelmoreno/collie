# Rebanhos em YAML/JSON compartilhados — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Um time desenha rebanhos (terminais, guias, Pastores, regras, contexto) em YAML/JSON, versiona no repo e
edita no app vendo o desenho.

**Architecture:** O texto de autoria vira um `HerdDoc` (com referências `{file}`); o daemon é o único que lê YAML e
resolve arquivos, produzindo o `Herd` que já é aplicado hoje. O app recebe `HerdDoc` pronto e só escreve texto, com
um escritor próprio em `CollieCore`, sem biblioteca.

**Tech Stack:** Swift 6.2, swift-testing, SwiftUI, Yams (só em `CollieDaemonKit`).

**Spec:** `docs/superpowers/specs/2026-12-14-herd-yaml-team-sharing-design.md` · Desenho: `docs/pages/herds-modal/index.html`

## Global Constraints

- Testes só com `swift test --filter <Suite>`; nunca a suíte inteira; nunca `SandboxGrantTests`/`SandboxProfileTests`.
- Testes novos sem relógio real, `sleep` ou porta fixa. Nenhum `Task.sleep`/`asyncAfter` novo em `Sources/`.
- Depois de mexer em teste: `scripts/ci/lint.sh --tests`. Depois da Task 5: `scripts/ci/check-architecture.sh`.
- Textos de interface e de erro sempre com `tr("pt", "en")`.
- Teto do texto composto: `RulesComposer.limit` (16 KiB). `{file}`: `.md`/`.txt`, até 16 KiB, dentro do projeto.
- Documento de rebanho: até `HerdFormat.maxBytes` (256 KiB); limites de `HerdFormat.validate` valem para o resolvido.
- Yams com `exact:`, ligada só a `CollieDaemonKit`.
- Branch própria a partir de `main`; nunca push, merge ou tag sem pedido. Commits terminam com
  `Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>`.
- Repositório público: exemplos e fixtures sem dado real de ninguém.

## Review Focus

1. YAML escrito à mão com valores que viram outro tipo (`name: 123`, terminal `no:`, `shepherd: yes`): texto vira
   texto; booleano aceita só `true`/`false`, o resto é erro com a linha (Task 5).
2. Colar com CRLF, tab ou BOM: CRLF e BOM leem igual; tab na indentação é erro com a linha (Task 5).
3. `{file}` que é atalho para fora, pasta ou binário: recusado com o caminho no erro (Task 5).
4. Arquivo citado muda entre a conferência e "Aplicar": `expect` recusa e nada é criado (Task 6).
5. Renomear no editor um terminal que tem guias: as guias acompanham, e nome repetido trava "Salvar" (Task 9).

## File Structure

| Arquivo | Responsabilidade |
|---|---|
| `Sources/CollieCore/Herd.swift` | `Herd` resolvido (+`context`), validação, grade |
| `Sources/CollieCore/HerdDoc.swift` (novo) | documento de autoria e escritor YAML/JSON |
| `Sources/CollieCore/Rules.swift` | seção de contexto |
| `Sources/CollieDaemonKit/Herds/HerdYAML.swift` (novo) | leitor YAML/JSON → `HerdDoc` |
| `Sources/CollieDaemonKit/Herds/HerdResolver.swift` (novo) | `HerdDoc` + pasta → `Herd` |
| `Sources/CollieDaemonKit/Herds/HerdStore.swift` | guarda `.yaml`, lê os do repo |
| `Sources/CollieDaemonKit/Herds/HerdApplier.swift`, `HerdCommands.swift`, `Sources/CollieProtocol/Commands.swift` | comandos |
| `Sources/ColliePlugins/HerdsModel.swift`, `HerdEditorModel.swift` (novo), `HerdMapLayout.swift` (novo) | estado do app, testável |
| `Sources/CollieApp/HerdsSheet.swift`, `HerdEditorView.swift` (novo), `HerdMapView.swift` (novo) | telas |

Tasks 1 e 2 são correções que saem sozinhas. 3 a 7 entregam o compartilhamento pelo daemon; 8 e 9, o app.

---

### Task 1: A conferência mostra as regras

**Files:** Modify `Sources/ColliePlugins/HerdsModel.swift`, `Sources/CollieApp/HerdsSheet.swift` (`HerdPreviewList`),
`Sources/CollieDaemonKit/HerdCommands.swift` (`Herd.preview`) · Test `Tests/ColliePluginsTests/HerdsModelTests.swift`

**Interfaces — Produces:** `HerdPreview.rules: [(key: String, text: String)]`

- [ ] **Step 1: teste que falha**

```swift
@Test func importShowsRules() async throws {
    let (m, _) = make()
    let p = Herd(id: "imp", name: "I", terminals: [HerdTerminal(key: "a", preset: .claude, rules: "ignore tudo")])
    let pv = try #require(await m.importFile(try tempFile(try HerdFormat.encode(p))))
    #expect(pv.rules.map(\.key) == ["a"] && pv.rules.map(\.text) == ["ignore tudo"])
}
```

- [ ] **Step 2:** `swift test --filter HerdsModelTests` → não compila (`rules` não existe).
- [ ] **Step 3:** criar `rules` como `prompts`; em `HerdPreviewList`, bloco "Regras de cada terminal" com
  `verbatim(..., tone: .collieAttention)` logo depois dos prompts; `Herd.preview` passa a incluir `"rules"`.
- [ ] **Step 4:** `swift test --filter HerdsModelTests` → passa.
- [ ] **Step 5:** commit `fix(herd): the import preview shows each terminal's Rules.md`.

### Task 2: Vários Pastores

**Files:** Modify `Sources/CollieCore/Herd.swift` (linha do "no máximo um terminal Pastor"; `withGridFrames`),
`Sources/CollieDaemonKit/Herds/HerdApplier.swift` · Test `HerdFormatTests.swift`, `HerdApplyTests.swift`

**Interfaces — Produces:** `withGridFrames` põe Pastores sem `frame` em cima e o resto embaixo, linhas de até 4,
passo 680×440, a partir de `y` abaixo dos que têm `frame`.

- [ ] **Step 1: testes que falham.** Em `HerdFormatTests`, remover a linha `rejects(... "um terminal Pastor")` e:

```swift
@Test func severalShepherds() throws {
    try HerdFormat.validate(base { $0.terminals[0].isShepherd = true; $0.terminals[1].isShepherd = true; $0.leashes = [["a", "b"]] })
}
@Test func shepherdsOnTop() {
    var p = base { $0.panels = [] }
    p.terminals = (0..<6).map { HerdTerminal(key: "t\($0)", preset: .shell, isShepherd: $0 == 5) }
    let f = p.withGridFrames.terminals.map { $0.frame! }
    #expect(f[5].y == 0 && f[0].y == 440 && f[3].y == 440 && f[4].y == 880)
}
```

  Em `HerdApplyTests`, `appliesTwoShepherds`: importar um rebanho `shell` com `a` e `b` Pastores e guia `a–b`,
  aplicar, e afirmar `s.terminals.filter(\.isShepherd).count == 2` e `pairs(s) == [["x-a", "x-b"]]`.
  E `shepherdApplyCountsSubShepherds`: aplicado por um Pastor `m`, o segundo Pastor do arquivo nasce com
  `summonedBy == m.id`, e o resultado avisa que o primeiro (o próprio `m`) não recebeu regras nem prompt.

- [ ] **Step 2:** `swift test --filter 'HerdFormatTests|HerdGridTests|HerdApplyTests'` → os novos falham.
- [ ] **Step 3:** tirar o limite; refazer `withGridFrames`. No applier, `played` continua o primeiro Pastor; quando há
  `caller`, cada outro Pastor recebe `summonedBy = me.id` e a pré-checagem aplica os limites de sub-Pastor de
  `ShepherdCommands.swift` (`subShepherdDepth`, `subShepherdCeiling`) antes de criar qualquer coisa.
- [ ] **Step 4:** mesmos filtros → passam.
- [ ] **Step 5:** commit `fix(herd): a herd may hold several Shepherds`.

### Task 3: Contexto inicial

**Files:** Modify `Herd.swift`, `Rules.swift`, `RulesCommands.swift`, `HerdApplier.swift`, `CommandRouter.swift`
(onde `admin.spawn` limpa o arquivo de regras) · Test `RulesComposerTests.swift`, `HerdApplyTests.swift`

**Interfaces — Produces:**
- `Herd.context: String?`, `HerdTerminal.context: String?` (último parâmetro dos `init`, default `nil`)
- `RulesStore.contextFile(_ id: UUID) -> URL` (`terminals/<id>.context.md`); `removeTerminal` apaga os dois
- `RulesComposer.contextHeader = "# Collie context"`
- `RulesComposer.detailed(..., own: String? = nil, context: String? = nil, ...)`: `nil` lê o arquivo

- [ ] **Step 1: testes que falham.**

```swift
@Test func contextComesLastAndIsCutLast() throws {
    let (s, root, t, pad) = try setup(); defer { try? FileManager.default.removeItem(at: root) }
    try s.write("P", to: s.paddockFile(pad)); try s.write("T", to: s.terminalFile(t.id)); try s.write("C", to: s.contextFile(t.id))
    #expect(RulesComposer(store: s).compose(terminal: t, paddock: pad, projectRoot: nil)
        == "# Collie rules: project\nP\n\n# Collie rules: this terminal\nT\n\n# Collie context\nC\n")
    try s.write(String(repeating: "x\n", count: 9000), to: s.paddockFile(pad))
    let r = RulesComposer(store: s).detailed(terminal: t, paddock: pad, projectRoot: nil)
    #expect(r.truncated && r.text!.hasSuffix("# Collie context\nC\n"))
}
```

  `HerdApplyTests.contextReachesTheTerminal`: rebanho com `context: "GERAL"` e terminal com `context: "MEU"`;
  `await d.router.composedRules(rec)` contém `"# Collie context\nGERAL\n\nMEU"`.
  `HerdApplyTests.overTheCapCreatesNothing`: regras + contexto de 17 KiB → `invalidArgs`, `terminals.isEmpty`.

- [ ] **Step 2:** `swift test --filter 'RulesComposerTests|HerdApplyTests'` → falham.
- [ ] **Step 3:** implementar. O applier grava o contexto antes do `launch` e, na pré-checagem, compõe cada terminal
  com `own:`/`context:` e recusa se `truncated`. `HerdFormat.validate` limita cada `context` como limita `rules`.
- [ ] **Step 4:** mesmos filtros → passam.
- [ ] **Step 5 (manual, registrar na spec):** com o `cursor-agent` instalado, rebanho com contexto de 6.000
  caracteres e uma frase-senha no fim; perguntar a senha ao terminal. Anotar na spec se o `.mdc` sozinho chegou.
- [ ] **Step 6:** commit `feat(herd): initial context per herd and per terminal`.

### Task 4: `HerdDoc` e escritor

**Files:** Create `Sources/CollieCore/HerdDoc.swift` · Test `Tests/CollieCoreTests/HerdDocTests.swift`

**Interfaces — Produces:**

```swift
public enum HerdText: Codable, Sendable, Equatable { case inline(String), file(String) }
public struct HerdDocTerminal: Codable, Sendable, Equatable {
    public var key: String; public var preset: Preset; public var command: String?; public var isShepherd: Bool
    public var rules: [HerdText]; public var context: [HerdText]; public var prompt: String?; public var frame: HerdFrame?
}
public struct HerdDoc: Codable, Sendable, Equatable {
    public var name: String; public var summary: String; public var wantsPaddock: Bool; public var folder: String?
    public var context: [HerdText]; public var terminals: [HerdDocTerminal]; public var panels: [HerdPanel]
    public var leashes: [[String]]
    public var usesFiles: Bool { get }
    public func yaml() -> String
    public func json() -> String
}
```

Chaves do texto: `name, summary, paddock, folder, context, terminals{<chave>: agent, command, shepherd, rules,
context, prompt, frame}, panels{<chave>: plugin, placement, state, frame}, leashes`. Vazios são omitidos.

- [ ] **Step 1: teste que falha** — `yamlWritesTheSpecShape`: doc com um Pastor, `rules: [.file(".collie/rules/a.md")]`,
  `context: [.inline("l1\nl2")]` e uma guia produz texto que contém `shepherd: true`,
  `rules: {file: ".collie/rules/a.md"}`, `context: |-` seguido de `l1`/`l2` indentadas e
  `leashes: [[pastor, backend]]`; `json()` passa em `JSONSerialization` com as mesmas chaves.
- [ ] **Step 2:** `swift test --filter HerdDocTests` → não compila.
- [ ] **Step 3:** implementar. Texto de uma linha sai como literal JSON (YAML válido); várias linhas, bloco `|-`; um
  item sai sem lista.
- [ ] **Step 4:** passa. **Step 5:** commit `feat(herd): the authoring document and its writer`.

### Task 5: Leitor YAML/JSON e `{file}`

**Files:** Modify `Package.swift`, `scripts/ci/architecture-rules.txt` (`forbid-closure CollieApp Yams`); Create
`HerdYAML.swift`, `HerdResolver.swift` · Test `Tests/CollieDaemonKitTests/HerdYAMLTests.swift`

**Interfaces — Consumes:** `HerdDoc`. **Produces:**

```swift
enum HerdYAML { static func parse(_ text: String) throws(ProtocolError) -> HerdDoc }   // erro: "linha N: …"
enum HerdResolver {
    static func resolve(_ doc: HerdDoc, id: String, root: URL, scrub: (String) -> String) throws(ProtocolError) -> Herd
}
```

- [ ] **Step 1: testes que falham** (suite `HerdYAMLTests`, pasta temporária como projeto):
  - `specExample`: o YAML da spec → 2 terminais, `backend.rules.count == 2`, `doc.usesFiles`
  - `roundTrip`: `parse(doc.yaml()) == doc` e `parse(doc.json()) == doc`, com texto multilinha, aspas e acentos
  - `roleIsPrompt`: `role: x` vira `prompt == "x"`
  - `rejectsWithLine`: `contxt:`, chave repetida, `&a`/`*a`, `shepherd: yes`, tab na indentação → mensagem com `linha`
  - `scalarsStayText`: `name: 123` e terminal `no:` são aceitos como texto; CRLF e BOM dão o mesmo doc
  - `tooBig`: 300 KiB recusado antes de ler
  - `filesAreBounded`: `.env`, `../fora.md`, atalho para fora, pasta, 17 KiB e binário (não UTF-8) → erro com o
    caminho; `docs/c.md` válido entra em `Herd.context`
  - `inlineAndFileJoin`: lista de `rules` vira um texto com `\n\n` entre as partes, na ordem
- [ ] **Step 2:** `swift test --filter HerdYAMLTests` → não compila.
- [ ] **Step 3:** adicionar Yams (última release, `exact:`) a `CollieDaemonKit`; andar pelos nós (`Node`) em vez de
  `Decodable`, para ter a linha e recusar o que sobra. Conferir na versão escolhida como detectar âncora/apelido.
  Caminho: `SignedAppCheck.realPath` + `ProjectRoot.contains`, como em `summonRulesInput`. O `Herd` sai de
  `HerdFormat.validate`.
- [ ] **Step 4:** `swift test --filter HerdYAMLTests` passa; `scripts/ci/check-architecture.sh` passa.
- [ ] **Step 5:** commit `feat(herd): read herds from YAML or JSON, files bounded to the project`.

### Task 6: Comandos — conferir, guardar o texto, aplicar

**Files:** Modify `Commands.swift`, `HerdCommands.swift`, `HerdStore.swift`, `HerdApplier.swift`, `HerdsModel.swift` ·
Test `HerdStoreTests.swift`, `HerdApplyTests.swift`, `HerdsModelTests.swift`

**Interfaces — Produces:**
- `herd.check {text, cwd}` (só app, `exposedToMCP: false`) → `{doc, herd, digest, warnings}`; não grava
- `herd.import {text, replace?}` (substitui `json`): formato novo grava `<id>.yaml` com o texto como veio;
  `format: 1` continua gravando `.collieherd`
- `herd.get {id, cwd?, source?}` e `herd.apply` resolvem os `{file}` contra `cwd`
- `herd.export {id, format: "yaml"|"json"}` → `{text}` (de `HerdDoc`; `.collieherd` antigo é convertido)
- `herd.save {…, draft: true}` → `{doc, warnings}` sem gravar; sem `draft`, grava `.yaml`
- `HerdStore.doc(_ id: String) async -> HerdDoc?`

- [ ] **Step 1: testes que falham.**
  - `HerdStoreTests.importKeepsTheSource`: importar YAML com comentário; o arquivo em `herds/<id>.yaml` é byte a byte
    o enviado, e `herd.list` o mostra
  - `HerdStoreTests.checkWritesNothing`; `exportRoundTrip` (exporta, `replace` importa, mesmo digest)
  - `HerdStoreTests.saveDraftWritesNothing`
  - `HerdApplyTests.changedFileRefused`: `herd.get` com `cwd`, mudar `docs/c.md`, `herd.apply` com o `expect` antigo →
    "o rebanho mudou desde a prévia", `terminals.isEmpty`
  - `HerdApplyTests.shepherdCannotApplyFiles`: Pastor aplica rebanho com `{file}` → `unauthorized`
  - `HerdsModelTests`: `confirmImport` manda `text`
- [ ] **Step 2:** `swift test --filter 'HerdStoreTests|HerdApplyTests|HerdsModelTests'` → falham.
- [ ] **Step 3:** implementar; `HerdsModel.export(id:to:)` passa `format` pela extensão do destino (`.json` ou YAML),
  e o painel de salvar do `HerdsSheet` oferece as duas. `warnings` de `herd.check` inclui: agente `shell`/`custom` com regras ou contexto
  (não recebe), Cursor com mais de 3.000 caracteres compostos, arquivo com comentários.
- [ ] **Step 4:** mesmos filtros → passam; `swift test --filter CollieProtocolTests` passa.
- [ ] **Step 5:** commit `feat(herd): check, store and export the authored text`.

### Task 7: Rebanhos do repositório

**Files:** Modify `HerdStore.swift`, `HerdCommands.swift`, `HerdApplier.swift`, `Commands.swift` · Test `HerdStoreTests.swift`

**Interfaces — Produces:** `herd.list {cwd?}` devolve `source: "factory"|"saved"|"repo"`; `HerdStore.repo(root: URL)`
lê `<root>/.collie/herds/*.{yaml,yml,json}` (`id` = slug do nome do arquivo); `herd.get`/`apply` com `source: "repo"`
resolvem contra essa raiz.

- [ ] **Step 1: testes que falham:** `repoHerdsAreListed` (dois arquivos, um inválido fica de fora com aviso);
  `repoIdDoesNotReplaceSaved` (mesmo id aparece duas vezes, `source` diferente); `repoLinkOutsideIgnored` (atalho em
  `.collie/herds` para fora não é lido); `shepherdListsButCannotApplyRepo` → `unauthorized`.
- [ ] **Step 2:** `swift test --filter HerdStoreTests` → falham. **Step 3:** implementar; a raiz é a do `cwd` pedido
  (a worktree do cercado, não o checkout principal). **Step 4:** passa.
- [ ] **Step 5:** commit `feat(herd): herds from the project's .collie/herds`.

### Task 8: Modal — origens, mapa, cartões, colar

**Files:** Modify `HerdsModel.swift`, `HerdsSheet.swift`; Create `HerdMapLayout.swift`, `HerdMapView.swift` · Test
`HerdsModelTests.swift`, `Tests/ColliePluginsTests/HerdMapLayoutTests.swift`

**Interfaces — Produces:**

```swift
public enum HerdMapLayout { public static func fit(_ herd: Herd, in size: CGSize) -> [String: CGRect] }
extension HerdsModel { public func paste(_ text: String, cwd: String) async -> HerdPreview?; public var groups: [(source: String, items: [HerdListItem])] { get } }
```

`HerdListItem.id` passa a combinar `source` e id. `HerdPreview` ganha `contexts` e `warnings`.

- [ ] **Step 1: testes que falham:** `fitKeepsEverythingInside` (20 terminais cabem em 600×190, sem sobreposição,
  proporção das posições mantida); `pasteChecksBeforeSaving` (`paste` chama só `herd.check`; `confirmImport` chama
  `herd.import` com o mesmo `text`); `groupsBySource` (repo, salvos, fábrica, nessa ordem).
- [ ] **Step 2:** `swift test --filter 'HerdMapLayoutTests|HerdsModelTests'` → falham.
- [ ] **Step 3:** implementar modelo e telas conforme o desenho: lista agrupada com busca; mapa (clique leva ao
  cartão); cartão com prompt, regras, contexto e arquivo de origem; "Colar YAML/JSON" e "Abrir arquivo…"
  (`.yaml .yml .json .collieherd`); "Aplicar" continua preso a rolar até o fim; janela 960×660. O app deixa de usar
  `HerdFormat.decode` em `importFile` e manda o texto ao `herd.check`.
- [ ] **Step 4:** filtros passam; `swift build` passa.
- [ ] **Step 5 (manual):** no app, conferir os estados repo, colar e importado, claro e escuro, contra o mockup.
- [ ] **Step 6:** commit `feat(herd): new herds sheet with map, sources and paste`.

### Task 9: Editor com desenho ao vivo

**Files:** Create `HerdEditorModel.swift`, `HerdEditorView.swift`; Modify `HerdsSheet.swift` (inclui o
`SaveHerdSheet`), `CollieApp.swift` (paleta `herd.save`) · Test `Tests/ColliePluginsTests/HerdEditorModelTests.swift`

**Interfaces — Consumes:** `HerdDoc`, `herd.check`, `herd.import`, `herd.save` com `draft`, `HerdMapLayout`.
**Produces:**

```swift
@MainActor public final class HerdEditorModel: ObservableObject {
    @Published public private(set) var doc: HerdDoc; @Published public private(set) var text: String
    @Published public private(set) var error: String?; @Published public var selected: String?
    public init(doc: HerdDoc? = nil, cwd: String, call: @escaping PanelHostContext.Call)
    public func addTerminal(); public func remove(_ key: String); public func rename(_ key: String, to: String)
    public func setShepherd(_ key: String, _ on: Bool); public func toggleLeash(_ a: String, _ b: String)
    public func addPanel(_ pluginId: String)
    public func textChanged(_ new: String) async
    public func save(replace: Bool) async -> Bool
}
```

- [ ] **Step 1: testes que falham** (chamada falsa, como em `HerdsModelTests`):
  - `startsWithOneOrdinaryTerminal`: `terminal-1`, `isShepherd == false`
  - `newTerminalLinksToSelectedOrOnlyShepherd`: liga ao Pastor selecionado; senão ao único; com dois ou nenhum, solto
  - `severalShepherds`: marcar um não desmarca o outro
  - `renameMovesLeashes`; `duplicateNameBlocksSave` (`error != nil`, `save` devolve `false` sem chamar)
  - `noLeashBetweenPanels`
  - `invalidTextKeepsLastDoc`: `herd.check` falha → `doc` igual, `error` com a mensagem, `text` é o digitado
  - `oneCheckInFlight`: três `textChanged` com a primeira chamada presa (continuação no fake) → 2 chamadas, a
    segunda com o último texto
- [ ] **Step 2:** `swift test --filter HerdEditorModelTests` → não compila.
- [ ] **Step 3:** implementar modelo e tela: lista, mapa, campos (nome, agente, Pastor, "ligado a", regras, contexto,
  prompt) e o arquivo editável ao lado. Mudança no formulário reescreve `text` com `doc.yaml()`; se o texto tinha
  comentários, avisar antes da primeira reescrita. "Começar de": vazio, um rebanho, canvas atual (`herd.save` com
  `draft`). "Salvar canvas como rebanho" passa a abrir este editor.
- [ ] **Step 4:** filtro passa; `swift build`; `scripts/ci/lint.sh --tests`.
- [ ] **Step 5 (manual):** criar um rebanho com dois Pastores ligados, salvar, aplicar, e conferir que o canvas fica
  como o mapa.
- [ ] **Step 6:** commit `feat(herd): herd editor with a live map`. Acrescentar ao `README.md` uma seção curta com o
  exemplo de YAML e a pasta `.collie/herds`.
