import Foundation

/// bl-2: why a bay's land is off, computed by the daemon (`bay.list`'s `landBlock`) and shown by the app under the
/// disabled button. Pure: `reason` takes what the daemon already knows of the bay; nil: nothing in the way.
public enum BayLandBlock: Sendable, Equatable {
    case notReady, noLandRule, precheckPending, precheckFailed(String), empty
    /// bl-4/bl-5: the bay's work is already in the base; the value is the branch the detection used (the paddock's HEAD:
    /// its branch name, `HEAD` when detached).
    case contained(String)

    /// The first cause that holds, in this fixed order: `.contained`, `.notReady`, `.noLandRule`, `.precheckPending`,
    /// `.precheckFailed`, `.empty`. bl-5: a contained bay is contained in any non-final state (a `bloqueado` one merged by
    /// hand says so, not "the pre-check failed"). `checking`: a land flow of the bay is running; `failed`: the block's line
    /// of a `bloqueado` bay; `commits` nil: git could not count (not empty); `base`: the branch the containment used.
    public static func reason(state: Bay.State, hasRule: Bool, checking: Bool = false, failed: String? = nil,
                              commits: Int? = nil, contained: Bool = false, base: String = "HEAD") -> BayLandBlock? {
        if contained { return .contained(base) }
        if state == .ativo { return .notReady }
        if !hasRule { return .noLandRule }
        if checking || state == .verificando { return .precheckPending }
        if state == .bloqueado { return .precheckFailed(failed ?? "") }
        if commits == 0 { return .empty }
        return nil
    }

    public var kind: String {
        switch self {
        case .notReady: "notReady"
        case .noLandRule: "noLandRule"
        case .precheckPending: "precheckPending"
        case .precheckFailed: "precheckFailed"
        case .empty: "empty"
        case .contained: "contained"
        }
    }

    /// The short line under the button.
    public var short: String {
        switch self {
        case .notReady: tr("a baia ainda está ativa: marque como pronta (`collie bay ready`)",
                           "the bay is still active: mark it ready (`collie bay ready`)")
        case .noLandRule: tr("sem `factory.land` no collie-work.json commitado na base",
                             "no `factory.land` in the collie-work.json committed on the base")
        case .precheckPending: tr("pré-verificação em andamento", "pre-check in progress")
        case .precheckFailed(let m): m.isEmpty ? tr("a pré-verificação falhou", "the pre-check failed")
                                               : tr("a pré-verificação falhou: \(m)", "the pre-check failed: \(m)")
        case .empty: tr("nenhum commit da baia sobre a base", "no bay commit over the base")
        case .contained(let base): tr("o trabalho dessa baia já está em \(base)", "this bay's work is already in \(base)")
        }
    }

    /// The full text (the button's help): the rule's whole message for `.noLandRule`, the short line otherwise.
    public func message(paddockPath: String, branch: String) -> String {
        self == .noLandRule ? Self.noLandRuleMessage(paddockPath: paddockPath, branch: branch) : short
    }

    /// The minimal rule, fixed (never read from the owner's file): values checked against `LandTests`/`LandMode`.
    public static let minimalRule = #""factory": { "land": { "tests": "smoke", "mode": "merge" } }"#

    /// The refusal of a land with no `factory.land`: which file on which branch, that the bay's worktree does not count
    /// and the change needs a commit, the minimal rule to copy, and that `factory.guardrails.land` is something else.
    public static func noLandRuleMessage(paddockPath: String, branch: String) -> String {
        let file = URL(fileURLWithPath: paddockPath).appendingPathComponent("collie-work.json").path
        return tr("""
            landing validado desligado: falta `factory.land` em \(file) no branch \(branch) (a base commitada do cercado). \
            O worktree da baia não conta: a regra só vale depois de commitada na base. Forma mínima:

                \(minimalRule)

            (tests: "smoke", "areas" ou {"command": "..."}; mode: "merge", "squash" ou "rebase"). \
            `factory.guardrails.land` é outra coisa: só aceita "manual" ou "factory-paddock".
            """, """
            validated landing is off: `factory.land` is missing from \(file) on branch \(branch) (the paddock's committed base). \
            The bay's worktree does not count: the rule only holds once committed on the base. Minimal form:

                \(minimalRule)

            (tests: "smoke", "areas" or {"command": "..."}; mode: "merge", "squash" or "rebase"). \
            `factory.guardrails.land` is something else: it only takes "manual" or "factory-paddock".
            """)
    }
}
