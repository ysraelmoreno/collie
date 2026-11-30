/// ob-1 (docs/superpowers/specs/onboarding/ob-1.md): the catalog of agent CLIs the onboarding can install, and the
/// choice of install plan. Pure: no process, no I/O, no network. Values are provisional until the ob-0 spike.
public struct AgentCatalogEntry: Sendable, Equatable {
    public let id: String
    public let name: String
    public let vendor: String
    public let preset: Preset
    public let bin: String
    /// brew argv without the leading "brew"; nil when there is no formula or cask.
    public let brew: [String]?
    /// The official installer, as one shell line.
    public let script: String
    /// "npm" when `script` needs npm; nil otherwise.
    public let needs: String?
    public let versionArgs: [String]
    /// Login command, run in a terminal.
    public let login: String

    public init(id: String, name: String, vendor: String, preset: Preset, bin: String, brew: [String]?,
                script: String, needs: String?, versionArgs: [String], login: String) {
        self.id = id
        self.name = name
        self.vendor = vendor
        self.preset = preset
        self.bin = bin
        self.brew = brew
        self.script = script
        self.needs = needs
        self.versionArgs = versionArgs
        self.login = login
    }
}

public enum AgentCatalog {
    public static let all: [AgentCatalogEntry] = [
        AgentCatalogEntry(id: "claude", name: "Claude Code", vendor: "Anthropic", preset: .claude, bin: "claude",
                          brew: ["install", "--cask", "claude-code"],
                          script: "curl -fsSL https://claude.ai/install.sh | bash", needs: nil,
                          versionArgs: ["--version"], login: "claude /login"),
        AgentCatalogEntry(id: "codex", name: "Codex", vendor: "OpenAI", preset: .codex, bin: "codex",
                          brew: ["install", "codex"],
                          script: "npm install -g @openai/codex", needs: "npm",
                          versionArgs: ["--version"], login: "codex login"),
        AgentCatalogEntry(id: "cursor", name: "Cursor Agent", vendor: "Anysphere", preset: .cursor, bin: "cursor-agent",
                          brew: ["install", "--cask", "cursor-cli"],
                          script: "curl https://cursor.com/install -fsS | bash", needs: nil,
                          versionArgs: ["--version"], login: "cursor-agent login"),
    ]

    public static func entry(_ id: String) -> AgentCatalogEntry? { all.first { $0.id == id } }

    /// Binary name accepted by the "Outro" card: ^[A-Za-z0-9._-]{1,64}$, and never "." nor "..".
    public static func validBinaryName(_ s: String) -> Bool {
        guard (1...64).contains(s.unicodeScalars.count), s != ".", s != ".." else { return false }
        return s.unicodeScalars.allSatisfy { c in
            ("a"..."z").contains(c) || ("A"..."Z").contains(c) || ("0"..."9").contains(c)
                || c == "." || c == "_" || c == "-"
        }
    }
}

public enum AgentInstallPlan: Sendable, Equatable {
    /// brew argv without "brew".
    case brew([String])
    case script(String)
    /// Readable reason.
    case blocked(String)

    public static func choose(_ e: AgentCatalogEntry, hasBrew: Bool, hasNpm: Bool) -> AgentInstallPlan {
        if hasBrew, let brew = e.brew { return .brew(brew) }
        if e.needs == "npm", !hasNpm {
            return .blocked(tr("\(e.name) precisa do Homebrew ou do npm, e nenhum dos dois foi encontrado.",
                               "\(e.name) needs Homebrew or npm, and neither was found."))
        }
        return .script(e.script)
    }
}
