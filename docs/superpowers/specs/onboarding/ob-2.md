# ob-2: instalador de CLIs de agente no daemon + comandos `agents.*`

Plano: `docs/superpowers/plans/2026-11-30-ai-onboarding.md` (ob-2). Usa `AgentCatalog`/`AgentInstallPlan` da ob-1 (`Sources/CollieCore/AgentCatalog.swift`).
Modelo a seguir: `Sources/CollieDaemonKit/Android/AndroidInstaller.swift` + `Sources/CollieDaemonKit/AndroidCommands.swift`.

## O que construir

### 1. `Sources/CollieDaemonKit/Agents/AgentInstaller.swift` (novo)
```swift
typealias AgentRunner = @Sendable (_ executable: String, _ args: [String], _ env: [String: String], _ timeout: Duration)
    async throws -> (status: Int32, output: String)

struct AgentsStatus: Codable, Sendable, Equatable {
    struct Item: Codable, Sendable, Equatable { var id, state: String; var version, path: String?; var plan, command: String }
    struct Job: Codable, Sendable, Equatable { var id, phase: String; var lines: [String]; var error: String? }
    var brew: Bool, npm: Bool
    var items: [Item]
    var job: Job?
}
struct AgentWhich: Codable, Sendable, Equatable { var found: Bool; var path, version: String? }

actor AgentInstaller {
    init(env: @escaping @Sendable () async -> [String: String], home: String,
         locate: @escaping @Sendable (_ name: String, _ env: [String: String]) -> String? = <BinaryLocator.locate(name, env:, home:)?.path>,
         runner: @escaping AgentRunner = <BoundedProcess.run, stdout+stderr juntos>)
    func status() async -> AgentsStatus
    func start(id: String) async throws(ProtocolError) -> AgentsStatus.Job
    func cancel() async
    func which(bin: String) async throws(ProtocolError) -> AgentWhich
}
```
Regras:
- `brew`/`npm` = `locate("brew")`/`locate("npm")` não nulos. `items` na ordem de `AgentCatalog.all`.
- Item: binário encontrado → `state "ok"`, `path`, `version` = primeira ocorrência de `\d+(\.\d+)+` na saída de `<path> <versionArgs>` (teto 5 s; falha → `version nil`, continua `ok`). Não encontrado → plano de `AgentInstallPlan.choose(e, hasBrew:, hasNpm:)`: `.brew(argv)` → `state "missing"`, `plan "brew"`, `command "brew " + argv.joined(" ")`; `.script(s)` → `missing`, `script`, `s`; `.blocked(m)` → `state "blocked"`, `plan "blocked"`, `command m`.
- `start(id:)`: id fora do catálogo → `ProtocolError(.invalidArgs)`; já há job `running` → `.conflict`; plano `blocked` → `.unavailable` (sem criar job). Cria `Job(id:, phase: "running", lines: [])`, devolve na hora e roda em `Task`:
  - brew: `runner(<path do brew>, argv, env, .seconds(600))`; script: `runner("/bin/bash", ["-lc", script], env, .seconds(600))`. Nunca monta comando a partir do request: só o catálogo.
  - fim com status 0 → `done`; status ≠ 0 → `failed` com `error` não vazio; erro lançado → `failed`, salvo quando veio de `cancel()` → `cancelled`.
  - `lines` = últimas 40 linhas da saída.
  - O job terminado fica visível em `status().job` até o próximo `start`. Estado só em memória.
- `cancel()`: cancela a `Task` do job em curso (o runner real mata o grupo de processos); fase `cancelled`.
- `which(bin:)`: `AgentCatalog.validBinaryName` falso → `.invalidArgs`; senão `locate` + versão como acima; não achou → `found false`, `path nil`, `version nil`.
- O runner padrão usa `BoundedProcess.run` (grupo próprio, stdin `/dev/null`, teto de tempo). Roda no processo do daemon, fora de sandbox de terminal (o `brew` falha dentro do sandbox do Collie).

### 2. `Sources/CollieProtocol/Commands.swift`
Quatro `CommandSpec`, todos `exposedToMCP: false`, `timeoutSeconds: 10`, perto dos `android.*`:
`agents.status` (sem params), `agents.install` (`id`, string, obrigatório), `agents.cancel`, `agents.which` (`bin`, string, obrigatório).

### 3. `Sources/CollieDaemonKit/AgentCommands.swift` (novo) e `CommandRouter.swift`
- `extension CommandRouter { func agentsCommand(_ r: Request, peer: pid_t) async throws -> JSONValue }`, primeiro `try await adminOnly(r, peer: peer)`, depois despacha: status → JSON de `status()`; install → `{"job": …}`; cancel → `{}`; which → JSON de `which`.
- Roteamento: `if req.command.hasPrefix("agents.")` junto do `android.` (~linha 542).
- Propriedade `let agents: AgentInstaller` criada como `android` (~linha 280), com `env: { await userEnv.current() }` e `home: NSHomeDirectory()`.

### 4. Testes
- Copiar **sem alterar** `docs/superpowers/specs/onboarding/ob-2.AgentInstallerTests.swift.txt` para `Tests/CollieDaemonKitTests/AgentInstallerTests.swift` (o check confere o sha256 da cópia).
- Escrever `Tests/CollieDaemonKitTests/AgentCommandTests.swift` com pelo menos 2 testes: `agents.status` via admin responde `items` com 3 entradas; `agents.install` com token de terminal (não admin) é recusado.

## Critérios de aceite
- `Tests/CollieDaemonKitTests/AgentInstallerTests.swift` idêntico à fixture e passando; `AgentCommandTests` (≥ 2 testes) e `CommandsTests` passam.
- Os 4 comandos existem em `Commands.swift` com `exposedToMCP: false`.
- `AgentCommands.swift` chama `adminOnly`.
- Nada de `Process(` direto nem `sandbox-exec` no instalador.
