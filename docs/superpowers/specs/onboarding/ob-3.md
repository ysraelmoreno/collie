# ob-3: modelo do onboarding no app

Plano: `docs/superpowers/plans/2026-11-30-ai-onboarding.md` (ob-3). Modelo a seguir: `Sources/CollieApp/AndroidSetupModel.swift`.
Não depende do código da ob-2: só do JSON de `agents.status` descrito abaixo.

## O que construir
Arquivo novo `Sources/CollieApp/OnboardingModel.swift`.

```swift
struct AgentsStatusDTO: Equatable {
    struct Item: Equatable { var id, state: String; var version, path: String?; var plan, command: String }
    struct Job: Equatable { var id, phase: String; var lines: [String]; var error: String? }
    var brew: Bool, npm: Bool, items: [Item], job: Job?
    /// Tolerante (como AndroidSetupStatus.from): nil só quando não é objeto ou falta `items`; item sem `id` ou `state`
    /// é descartado; campos desconhecidos ignorados; `plan`/`command` ausentes viram "".
    static func from(_ v: JSONValue) -> AgentsStatusDTO?
}

enum OnboardingGate {
    static let doneKey = "onboarding.done"
    /// Conectado, não feito, nenhum terminal no workspace e `new.preset` ainda não gravado.
    static func shows(done: Bool, connected: Bool, terminals: [TerminalRecord], hasNewPreset: Bool) -> Bool
    /// Usuário antigo (já tem terminal ou `new.preset`) e ainda não marcado: quem chama grava done sem mostrar.
    static func markDoneSilently(done: Bool, terminals: [TerminalRecord], hasNewPreset: Bool) -> Bool
}

enum OnboardingPrefs {
    /// Há um selecionado pronto ("custom" conta quando `customFound`; os outros quando o item tem state "ok") e nada verificando.
    static func canContinue(status: AgentsStatusDTO, selected: Set<String>, customFound: Bool, checking: Bool) -> Bool
    /// Grava onboarding.done = true e new.preset (claude|codex|cursor|custom). Com "custom", new.command = comando sem
    /// espaços nas pontas; sem "custom", não toca new.command. Chaves de TerminalSheet.swift:35-36.
    static func finish(defaultId: String, customCommand: String?, defaults: UserDefaults)
    /// Só onboarding.done = true.
    static func skip(defaults: UserDefaults)
}
```

Também no mesmo arquivo: `@MainActor @Observable final class OnboardingModel` que guarda `step` (1…3), `selected`, `defaultId`, `customCommand`, `customWhich`, o último `AgentsStatusDTO`, e lê `agents.status` pelo `DaemonClient` (`adminCall`) a cada 1 s enquanto há job `running` e a cada 3 s fora disso, só enquanto a tela existe (como `AndroidPreferences`). Ações: `install(id)` → `agents.install`, `check(custom:)` → `agents.which` com debounce de 400 ms, `finish`/`skip` chamando `OnboardingPrefs`. A classe não tem teste nesta tarefa; a lógica testável fica nos enums acima.

## Critérios de aceite
- Copiar **sem alterar** `docs/superpowers/specs/onboarding/ob-3.OnboardingModelTests.swift.txt` para `Tests/CollieAppTests/OnboardingModelTests.swift`; ela passa (o check confere o sha256 da cópia).
- Mudança só em `Sources/CollieApp/OnboardingModel.swift` e na cópia do teste.
