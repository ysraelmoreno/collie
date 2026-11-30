# Onboarding de IAs (plano)

Objetivo: no primeiro uso, um modal "Which AIs do you want to work with?" lista Claude Code, Codex, Cursor Agent e "Outro", detecta o que está instalado, instala o que falta com um clique (Homebrew quando existir, senão o instalador oficial), oferece login e define o agente padrão do ⌘T. Design aprovado: `docs/pages/ai-onboarding/index.html` (Prévia).

Decisões do dono (2026-11-30):
- Homebrew presente → instala com `brew`; ausente → instalador oficial de cada CLI.
- Aparece **só no primeiro uso**. Não há reabertura pelas Preferências nesta entrega.
- Inclui o card **Outro** (comando custom, só detecção, sem instalar).

## Ordem e dependências
1. **ob-0** spike manual (sem código): confirmar os comandos externos. Bloqueia ob-1.
2. **ob-1** catálogo puro em `CollieCore`.
3. **ob-2** instalador no daemon + comandos `agents.*`. Depende da ob-1.
4. **ob-3** modelo do app (estado derivado, gate de primeiro uso, gravação do padrão). Depende da ob-1; pode correr em paralelo com a ob-2 usando respostas JSON de fixture.
5. **ob-4** a tela SwiftUI e a apresentação no `CollieApp`. Depende da ob-2 e da ob-3.
6. **ob-5** conferência visual contra a Prévia, `CHANGELOG.md`, `docs/feature-map.md`.

Seguro em paralelo: ob-2 // ob-3. Serial: ob-0 → ob-1 → (ob-2, ob-3) → ob-4 → ob-5.

## Review Focus (modos de falha mais prováveis)
1. **Instalador virando execução arbitrária:** `agents.install` aceita só um `id` do catálogo; o comando sai do catálogo no daemon, nunca do request. `agents.which` aceita só um nome de binário (`[A-Za-z0-9._-]{1,64}`), não roda nada além de `<bin> --version`. Os comandos `agents.*` são do app: `adminOnly`, `exposedToMCP: false`, recusados vindo de terminal.
2. **Rodar dentro de sandbox:** `brew` usa `sandbox-exec` e falha dentro do sandbox do Collie (memória e4fb43fb). A instalação roda no processo do daemon (fora do sandbox), nunca num terminal de agente. O login, que é interativo, é o único passo que abre terminal.
3. **PATH vazio do daemon:** daemon de launchd não tem PATH útil. Localizar sempre com `BinaryLocator.locate(_:env:home:)` usando `userEnv.current()`, e depois de instalar localizar de novo (o `brew` põe em `/opt/homebrew/bin`, o script em `~/.local/bin`).
4. **Primeiro uso para quem já usa:** um usuário que atualiza não pode ver o modal. O gate marca como feito, sem mostrar, quando já existe terminal no workspace ou `new.preset` já está gravado.
5. **Job preso ou duplicado:** um job por vez; o segundo `install` com job rodando responde `busy`. Teto de tempo (600 s) e processo morto no cancel/timeout (`BoundedProcess`/`LongProcess`, grupo próprio, stdin `/dev/null`). Estado do job só em memória, como no `AndroidInstaller`.

## ob-0: spike dos comandos externos (manual, dono)
Sem código. Registrar resultado em `docs/superpowers/spikes/2026-11-30-ai-onboarding-cli.md`. Conferir numa máquina real, **fora** de terminal do Collie:
- Nomes no Homebrew: `brew info --cask claude-code`, `brew info codex`, `brew info --cask cursor-cli` (este último não confirmado; se não existir, Cursor usa sempre o script).
- Scripts oficiais: `curl -fsSL https://claude.ai/install.sh | bash`, `npm install -g @openai/codex`, `curl https://cursor.com/install -fsS | bash`; para onde cada um instala o binário.
- Versão: `claude --version`, `codex --version`, `cursor-agent --version` (formato da saída, tempo).
- Estado de login sem interação: `codex login status`, `cursor-agent status`, e o equivalente do Claude (se não houver, login fica "desconhecido" e o botão aparece sempre).
- `brew install` disparado pelo daemon funciona sem prompt (sem sudo, sem TTY). Se o cask pedir senha, aquele item usa o script.
Saída: tabela final `id → brew, script, needs, versionArgs, loginCmd, loginStatusArgs?` que a ob-1 copia.

## ob-1: catálogo puro (`CollieCore`)
Arquivos: `Sources/CollieCore/AgentCatalog.swift` (novo), `Tests/CollieCoreTests/AgentCatalogTests.swift` (novo).
- `struct AgentCatalogEntry: Sendable, Equatable { id, name, vendor, preset: Preset, bin, brew: [String]?, script: String, needs: String?, versionArgs: [String], login: String, loginStatusArgs: [String]? }`. `preset` usa os casos existentes de `Preset` (`.claude`, `.codex`, `.cursor`).
- `enum AgentCatalog { static let all: [AgentCatalogEntry] }` com os três da ob-0.
- `enum AgentInstallPlan: Equatable { case brew([String]), script(String), blocked(String) }` e `static func choose(_ e: AgentCatalogEntry, hasBrew: Bool, hasNpm: Bool) -> AgentInstallPlan`: brew quando `hasBrew` e `e.brew != nil`; senão script, exceto quando `needs == "npm"` e `!hasNpm` → `blocked`.
- `static func validBinaryName(_ s: String) -> Bool` (regex do Review Focus 1).
- Testes: as 6 combinações de `choose`; `validBinaryName` recusa `/`, espaço, `..`, `;`, vazio, 65 chars.
Check: `swift test --disable-sandbox --filter AgentCatalogTests`.

## ob-2: instalador no daemon e comandos `agents.*`
Arquivos: `Sources/CollieDaemonKit/Agents/AgentInstaller.swift` (novo), `Sources/CollieDaemonKit/AgentCommands.swift` (novo, espelha `AndroidCommands.swift`), `Sources/CollieProtocol/Commands.swift` (4 `CommandSpec`), `Sources/CollieDaemonKit/CommandRouter.swift` (prefixo `agents.` junto de `android.`, ~542; propriedade `let agents: AgentInstaller` criada como `android` ~280), `Tests/CollieDaemonKitTests/AgentInstallerTests.swift`, `Tests/CollieDaemonKitTests/AgentCommandTests.swift` (novos).
- `actor AgentInstaller`, injeções como no `AndroidInstaller`: `env: @Sendable () async -> [String: String]`, `home`, `locate` (padrão `BinaryLocator.locate`), `runner` (padrão `BoundedProcess.run`), `clock`.
- `status() -> AgentsStatus { brew: Bool, npm: Bool, items: [{id, state: ok|missing|blocked, version?, path?, auth: yes|no|unknown, plan: brew|script|blocked, command}], job? }`. `command` é o texto exibido no log/tooltip. Versão por `versionArgs` com teto de 5 s; falha na versão → `ok` sem versão.
- `start(id:) throws -> Job`: id fora do catálogo → `invalidArgument`; job rodando → `busy`; plano `blocked` → `unavailable` com o motivo. Roda `brew install …` (argv, sem shell) ou `/bin/bash -lc <script>` com o env do usuário, teto 600 s. `Job { id, phase: running|done|failed|cancelled, lines: [String] (últimas 40), error? }`. Ao terminar, `status()` localiza de novo.
- `cancel()`: mata o grupo do processo; fase `cancelled`.
- `which(bin:) -> {found, path?, version?}` para o card Outro; nome inválido → `invalidArgument`.
- Comandos: `agents.status`, `agents.install --id`, `agents.cancel`, `agents.which --bin`; todos `exposedToMCP: false`, `timeoutSeconds: 10` (o install responde `{job}` na hora). Roteamento chama `adminOnly(r, peer:)` primeiro.
- Testes (runner e locate falsos, sem rede, sem brew real): escolha brew/script por `status`; `blocked` sem brew nem npm; segundo `start` → `busy`; id desconhecido recusado; `which` recusa `../x` e `a b`; cancel muda a fase; terminal (peer não-admin) recebe recusa em `agents.install`.
Check: `swift test --disable-sandbox --filter AgentInstallerTests --filter AgentCommandTests --filter CommandsTests`.

## ob-3: modelo do app
Arquivos: `Sources/CollieApp/OnboardingModel.swift` (novo), `Tests/CollieAppTests/OnboardingModelTests.swift` (novo).
- `struct AgentsStatusDTO` com `static func from(_ v: JSONValue) -> Self?`, tolerante como `AndroidSetupStatus.from`.
- `enum OnboardingGate { static let doneKey = "onboarding.done"; static func shows(done: Bool, connected: Bool, terminals: [TerminalRecord], hasNewPreset: Bool) -> Bool }`: mostra só quando conectado, `!done`, nenhum terminal no workspace e `new.preset` ausente. Fora isso (usuário antigo), quem chama grava `done = true` sem mostrar.
- `@MainActor @Observable final class OnboardingModel`: `step` (1…3), `selected: Set<String>`, `defaultId`, `custom: (cmd, which?)`; lê `agents.status` a cada 1 s enquanto há job, 3 s fora disso, só enquanto a tela existe (como `AndroidPreferences`). `canContinue` = há selecionado com estado `ok` e nada verificando.
- `finish(defaults:)` grava `onboarding.done = true`, `new.preset` (`claude`/`codex`/`cursor`, ou `custom`) e, para Outro, `new.command` = o comando digitado (chaves de `TerminalSheet.swift:35-36`). `skip()` grava só `onboarding.done`.
- Testes: as combinações do gate; `finish` com padrão Codex grava `new.preset = "codex"`; com Outro grava `custom` + `new.command`; `skip` não toca `new.preset`; decode tolerante (campo faltando → nil, item desconhecido ignorado).
Check: `swift test --disable-sandbox --filter OnboardingModelTests`.

## ob-4: tela e apresentação
Arquivos: `Sources/CollieApp/OnboardingSheet.swift` (novo), `Sources/CollieApp/CollieApp.swift` (`SheetKind` ~262 ganha `case onboarding`; apresentação ao conectar; `FirstRunView` ~498 fica escondido enquanto o onboarding está aberto).
- 3 passos como na Prévia: **Choose** (grade de cards com status/Instalar/progresso/log, card Outro com campo e `agents.which` com debounce de 400 ms), **Connect** (linha por agente, rádio de padrão, "Fazer login"), **Ready** (chips e "Abrir <padrão>").
- Textos com `tr(pt, en)`; título em inglês só quando `L10n.current == .en` ("Which AIs do you want to work with?") e "Com quais IAs você quer trabalhar?" em pt.
- "Fazer login" cria um terminal no Pasture com preset `.custom` e o comando de login do catálogo (ex.: `codex login`), pelo mesmo caminho do `TerminalSheet`; a linha passa a "Aguardando…" e o polling de `agents.status` atualiza `auth`. Com `auth: unknown`, o botão continua disponível e não bloqueia.
- "Abrir <padrão>" chama `finish` e abre a folha `.newTerminal(nil)` já com o padrão.
- Tokens do tema (`Color.collieSurface`, `.collieBorder`, `.collieText…`, `.collieUI`). Nada de `backdrop-filter`/animações de entrada que dependam de opacidade (na Prévia elas sumiram no snapshot; em SwiftUI usar `.transition(.opacity)` padrão).
- Sem teste de UI novo; o comportamento está coberto na ob-3.
Check: `swift build` e abrir o app numa conta limpa (`defaults delete <bundle> onboarding.done`).

## ob-5: conferência e docs
- Screenshots do app nos estados Misto / Sem brew / Sem brew nem npm, lado a lado com a Prévia.
- `CHANGELOG.md` (seção não lançada) e `docs/feature-map.md` (linha do onboarding).

## Mapa de arquivos
- ob-0: `docs/superpowers/spikes/2026-11-30-ai-onboarding-cli.md`.
- ob-1: `Sources/CollieCore/AgentCatalog.swift`, `Tests/CollieCoreTests/AgentCatalogTests.swift`.
- ob-2: `Sources/CollieDaemonKit/Agents/AgentInstaller.swift`, `Sources/CollieDaemonKit/AgentCommands.swift`, `Sources/CollieProtocol/Commands.swift`, `Sources/CollieDaemonKit/CommandRouter.swift`, `Tests/CollieDaemonKitTests/AgentInstallerTests.swift`, `Tests/CollieDaemonKitTests/AgentCommandTests.swift`.
- ob-3: `Sources/CollieApp/OnboardingModel.swift`, `Tests/CollieAppTests/OnboardingModelTests.swift`.
- ob-4: `Sources/CollieApp/OnboardingSheet.swift`, `Sources/CollieApp/CollieApp.swift`.
- ob-5: `CHANGELOG.md`, `docs/feature-map.md`.

## Fora do escopo
- Reabrir o onboarding pelas Preferências (decisão: só primeiro uso).
- Instalar o CLI do card Outro.
- Atualizar CLIs já instalados.
