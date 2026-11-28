import Foundation
import CollieCore
import CollieProtocol

/// l4-2: the landing rule of an andar, `factory.land` of the `collie-work.json` committed at the paddock's HEAD (the
/// base the owner controls), never the andar's worktree nor its branch: a rule loosened inside an andar only counts once
/// it has landed (decision c48d2762). `baseCommit` is the sha read, so the pre-check runs against that same commit.
struct AndarLandConfig: Sendable, Equatable {
    /// nil: no `collie-work.json` at the base, or one without `factory.land` (validated landing off).
    var rules: LandRules?
    var baseCommit: String

    static func load(paddock: Paddock) async -> Result<AndarLandConfig, ProtocolError> {
        let dir = URL(fileURLWithPath: paddock.path)
        func bad(_ m: String) -> ProtocolError {
            ProtocolError(code: .invalidArgs, message: RerailText.clean(tr("collie-work.json do HEAD do cercado: ", "collie-work.json at the paddock's HEAD: ") + m, max: 300))
        }
        guard let r = try? await GitRunner.run(["rev-parse", "--verify", "HEAD^{commit}"], in: dir, timeout: .seconds(30)), r.status == 0 else {
            return .failure(bad(tr("o HEAD do cercado não pôde ser lido", "the paddock's HEAD could not be read")))
        }
        let head = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        switch await WorkConfigFile.config(base: head, dir: dir) {
        case .success(let c): return .success(AndarLandConfig(rules: c?.factory?.landing, baseCommit: head))
        case .failure(let e): return .failure(bad(e.message))
        }
    }
}
