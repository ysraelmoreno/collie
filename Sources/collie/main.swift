import Foundation
import CollieCore
import CollieProtocol
import CollieDaemonKit
import CollieRunKit

// cr-2: the child of collie_run (Sandbox.run starts it), before anything else reads the environment
if CommandLine.arguments.dropFirst().first == Sandbox.childArgument { exit(Sandbox.child()) }

L10n.set(Lang.forCLI(env: ProcessInfo.processInfo.environment, setting: LanguagePreference.saved(root: Paths().root),
                     preferred: Locale.preferredLanguages))
let argv = Array(CommandLine.arguments.dropFirst())
if argv.first == "hook" {
    await HookCommands.run(Array(argv.dropFirst()))
    exit(0)
}
if argv.first == "mcp" { await MCPServer.run(); exit(0) }
exit(await CLI.run(argv))
