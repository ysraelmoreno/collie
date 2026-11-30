# ob-4: tela do onboarding (SwiftUI) e apresentação no app

Plano: `docs/superpowers/plans/2026-11-30-ai-onboarding.md` (ob-4). Design aprovado: `docs/pages/ai-onboarding/index.html`
(abrir no navegador ou na Prévia: é a referência visual e de textos). Usa `OnboardingModel`, `OnboardingGate` e
`OnboardingPrefs` de `Sources/CollieApp/OnboardingModel.swift` (ob-3) e os comandos `agents.*` (ob-2).

## O que construir

### 1. Peça pura testável: `enum OnboardingFlow` (em `Sources/CollieApp/OnboardingSheet.swift`)
```swift
enum OnboardingFlow {
    enum Presentation: Equatable { case show, markDoneSilently, none }
    /// Combina OnboardingGate.shows e OnboardingGate.markDoneSilently: show quando shows; senão markDoneSilently
    /// quando markDoneSilently; senão none.
    static func presentation(done: Bool, connected: Bool, terminals: [TerminalRecord], hasNewPreset: Bool) -> Presentation
    /// O terminal que o botão "Fazer login" cria: nome "login <bin>" (ex.: "login codex", "login cursor-agent"),
    /// preset .custom, comando = AgentCatalog.entry(id)?.login. nil para id fora do catálogo (inclui "custom").
    static func loginSpawn(for id: String) -> (name: String, preset: Preset, command: String)?
    /// Título do passo 1: "Which AIs do you want to work with?" em inglês, "Com quais IAs você quer trabalhar?" em pt.
    static func title(english: Bool) -> String
    /// Rótulo do botão principal do passo 3: "Abrir <nome>" / "Open <name>", com o nome do catálogo
    /// (ex.: "Abrir Codex"); para "custom", o primeiro token do comando (ex.: "Abrir gemini"); vazio → "Abrir terminal" / "Open terminal".
    static func finishLabel(defaultId: String, customCommand: String, english: Bool) -> String
}
```

### 2. `struct OnboardingSheet: View` (mesmo arquivo)
Três passos, como na Prévia, com `OnboardingModel` (`.task { await model.run() }` enquanto a folha existe):
- **Topo:** logo, "Welcome to Collie" / "Bem-vindo ao Collie", indicador de passos (Choose/Connect/Ready).
- **Passo 1 (Choose):** título de `OnboardingFlow.title`, subtítulo, grade de cards (Claude Code, Codex, Cursor Agent e "Outro"/"Other"). Cada card: marca, nome, vendor + `bin`, descrição curta, status (procurando / Instalado · vX / Não instalado + botão Instalar / barra de progresso enquanto o job do item roda / bloqueado com o motivo). Clicar no card seleciona (só se `ok`) ou instala (se `missing`). Card Outro: borda tracejada e um `TextField` que chama `model.check(custom:)`; status Encontrado · vX / não está no PATH. Abaixo: o log do job (`status.job.lines`, últimas 8, monoespaçado) e a dica "Homebrew detectado…" ou "Sem Homebrew: instalador oficial…" conforme `status.brew`. Rodapé: contagem de prontos, "Pular"/"Skip" (`model.skip()` e fecha) e "Continuar" habilitado por `model.canContinue`.
- **Passo 2 (Connect):** uma linha por selecionado pronto: rádio de padrão (`model.defaultId`), nome, comando de login em monoespaçado e botão "Fazer login"/"Sign in" que cria o terminal de `OnboardingFlow.loginSpawn` com `client.spawn(name:preset:command:cwd: NSHomeDirectory(), shepherd: false)` e mostra "Aguardando…". Para Outro: "Login pelo próprio CLI". Rodapé: Voltar / Continuar.
- **Passo 3 (Ready):** ícone de check, "You're all set"/"Tudo pronto", chips dos agentes prontos (padrão marcado), nota "Este assistente só aparece no primeiro uso…" e botão `OnboardingFlow.finishLabel`: chama `model.finish()`, fecha a folha e abre a folha de novo terminal (`.newTerminal(nil)`).
- Textos com `tr(pt, en)`. Cores/fontes do tema: `Color.collieSurface`, `.collieBorder`, `.collieText`, `.collieTextSecondary`, `.collieAccent` (ou os equivalentes que existirem em `CollieTheme`), `.collieUI(...)`. Largura ~720, altura máxima com rolagem interna.

### 3. Apresentação em `Sources/CollieApp/CollieApp.swift`
- `SheetKind` ganha `case onboarding` (com o `id` correspondente) e o `.sheet(item:)` desenha `OnboardingSheet`.
- Ao conectar (e quando a lista de terminais carrega), calcular `OnboardingFlow.presentation(done: UserDefaults.standard.bool(forKey: OnboardingGate.doneKey), connected:, terminals: client.terminals, hasNewPreset: UserDefaults.standard.string(forKey: "new.preset") != nil)`: `.show` → `sheet = .onboarding` (só se nenhuma outra folha estiver aberta); `.markDoneSilently` → grava `onboarding.done = true`; `.none` → nada.
- `FirstRunView` (overlay do canvas, ~linha 498) não aparece enquanto `sheet == .onboarding`.

### 4. Teste
Copiar **sem alterar** `docs/superpowers/specs/onboarding/ob-4.OnboardingFlowTests.swift.txt` para `Tests/CollieAppTests/OnboardingFlowTests.swift` (o check confere o sha256 da cópia).

## Critérios de aceite
- `OnboardingFlowTests` (cópia idêntica) passa.
- `swift build --product CollieApp` compila.
- `CollieApp.swift` tem `case onboarding`, usa `OnboardingFlow.presentation` e desenha `OnboardingSheet`.
- `OnboardingSheet.swift` chama `client.spawn` e `model.finish`/`model.skip`.
- Mudanças só em `Sources/CollieApp/OnboardingSheet.swift`, `Sources/CollieApp/CollieApp.swift` e na cópia do teste (e em `OnboardingModel.swift` apenas se faltar algo pequeno para a tela).
