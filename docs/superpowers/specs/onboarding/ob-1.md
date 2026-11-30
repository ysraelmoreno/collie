# ob-1: catálogo puro das CLIs de agente (CollieCore)

Plano: `docs/superpowers/plans/2026-11-30-ai-onboarding.md` (ob-1). Design: `docs/pages/ai-onboarding/index.html`.

## O que construir
Arquivo novo `Sources/CollieCore/AgentCatalog.swift`, só tipos puros (sem `Process`, sem I/O, sem rede).

```swift
public struct AgentCatalogEntry: Sendable, Equatable {
    public let id: String          // "claude" | "codex" | "cursor"
    public let name: String        // "Claude Code" | "Codex" | "Cursor Agent"
    public let vendor: String      // "Anthropic" | "OpenAI" | "Anysphere"
    public let preset: Preset      // .claude | .codex | .cursor (enum existente em Workspace.swift)
    public let bin: String         // "claude" | "codex" | "cursor-agent"
    public let brew: [String]?     // argv do brew, sem o "brew" inicial (ex.: ["install", "--cask", "claude-code"])
    public let script: String      // instalador oficial (linha de shell)
    public let needs: String?      // "npm" quando o script precisa de npm; nil caso contrário
    public let versionArgs: [String]
    public let login: String       // comando de login rodado num terminal
    // init público com esses rótulos, nessa ordem
}

public enum AgentCatalog {
    public static let all: [AgentCatalogEntry]          // nesta ordem: claude, codex, cursor
    public static func entry(_ id: String) -> AgentCatalogEntry?
    /// Nome de binário aceito pelo card "Outro": ^[A-Za-z0-9._-]{1,64}$, e nunca "." nem "..".
    public static func validBinaryName(_ s: String) -> Bool
}

public enum AgentInstallPlan: Sendable, Equatable {
    case brew([String])   // argv sem "brew"
    case script(String)
    case blocked(String)  // motivo legível, com tr(pt, en)
    public static func choose(_ e: AgentCatalogEntry, hasBrew: Bool, hasNpm: Bool) -> AgentInstallPlan
}
```

Valores (provisórios até o spike ob-0):

| id | name | vendor | bin | brew | script | needs | versionArgs | login |
|---|---|---|---|---|---|---|---|---|
| claude | Claude Code | Anthropic | claude | install --cask claude-code | `curl -fsSL https://claude.ai/install.sh \| bash` | nil | --version | `claude /login` |
| codex | Codex | OpenAI | codex | install codex | `npm install -g @openai/codex` | npm | --version | `codex login` |
| cursor | Cursor Agent | Anysphere | cursor-agent | install --cask cursor-cli | `curl https://cursor.com/install -fsS \| bash` | nil | --version | `cursor-agent login` |

Regra de `choose`: `hasBrew` e `brew != nil` → `.brew(brew)`; senão, `needs == "npm"` e `!hasNpm` → `.blocked(motivo)`; senão `.script(script)`.

## Critérios de aceite
- O teste já escrito `Tests/CollieCoreTests/AgentCatalogTests.swift` passa **sem ser alterado** (o check confere o sha256 dele).
- Mudança só em `Sources/CollieCore/AgentCatalog.swift`.
- Sem dependência nova em `Package.swift`.
