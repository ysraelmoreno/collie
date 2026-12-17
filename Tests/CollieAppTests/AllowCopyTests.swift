import Testing
import Foundation
import CollieCore
import CollieTheme
@testable import CollieApp

private func app(_ app: String, kind: AppCard.Kind = .confirm, call: String = "x", name: String? = nil) -> AppCard {
    AppCard(kind: kind, paddock: UUID(), paddockName: "feat", app: app, name: name ?? app, base: nil, call: call, by: nil)
}

@MainActor private var requests: [(name: String, grants: [AllowScope])] {
    [("sandbox", AllowCopy.sandbox), ("leash", AllowCopy.leash),
     ("restart", AllowCopy.grants(app("restart"))), ("work-loop", AllowCopy.grants(app("work-loop"))),
     ("network", AllowCopy.grants(app("network"))), ("fab-run", AllowCopy.grants(app("fab-run"))),
     ("fab-discover", AllowCopy.grants(app("fab-discover"))), ("fab-ask", AllowCopy.grants(app("fab-ask"))),
     ("approve", AllowCopy.grants(app("meu-app", kind: .approve)))]
}

@MainActor @Test(.appPT) func cadaPedidoTemSeusRotulos() {
    let table = Dictionary(uniqueKeysWithValues: requests.map { ($0.name, AllowCopy.titles($0.grants)) })
    #expect(table == [
        "sandbox": ["Permitir este caminho", "Permitir a pasta"],
        "leash": ["Permitir"],
        "restart": ["Permitir nesta sessão", "Permitir só esta vez"],
        "work-loop": ["Permitir sempre neste cercado", "Permitir só esta vez"],
        "network": ["Permitir a regra"],
        "fab-run": ["Permitir"],
        "fab-discover": ["Permitir"],
        "fab-ask": ["Permitir"],
        "approve": ["Permitir"],
    ])
    #expect(AllowCopy.deny == "Negar" && AllowCopy.allow == "Permitir")
}

@MainActor @Test(.appEN) func eachRequestHasItsLabels() {
    #expect(AllowCopy.titles(AllowCopy.sandbox) == ["Allow this path", "Allow the folder"])
    #expect(AllowCopy.titles(AllowCopy.grants(app("restart"))) == ["Allow this session", "Allow once"])
    #expect(AllowCopy.titles(AllowCopy.grants(app("work-loop"))) == ["Always allow in this paddock", "Allow once"])
    #expect(AllowCopy.titles(AllowCopy.grants(app("network"))) == ["Allow the rule"])
    #expect(AllowCopy.titles(AllowCopy.leash) == ["Allow"])
    #expect(AllowCopy.deny == "Deny")
    #expect(AllowCopy.reach(lot: false) == "Applies to this terminal only.")
}

@MainActor @Test(.appPT) func escopoLargoNuncaFicaSoComPermitir() {
    for scope in AllowScope.allCases where scope.wide {
        #expect(scope.line(app: "api")?.isEmpty == false, "\(scope)")
    }
    for scope in [AllowScope.session, .always, .rule, .folder] {
        #expect(scope.title(alone: true) != AllowCopy.allow, "\(scope)")
    }
    for r in requests {
        let titles = AllowCopy.titles(r.grants)
        #expect(Set(titles).count == titles.count, "\(r.name): \(titles)")
        #expect(titles.allSatisfy { $0.hasPrefix(AllowCopy.allow) }, "\(r.name)")
        if r.grants.count > 1 { #expect(!titles.contains(AllowCopy.allow), "\(r.name): \(titles)") }
        for scope in r.grants where scope.wide {
            #expect(scope.line(app: "api") != nil, "\(r.name): \(scope)")
        }
    }
    #expect(AllowScope.session.line(app: "api")?.contains("até a sessão do terminal acabar") == true)
    #expect(AllowScope.rule.line(app: "")?.contains("vale Negar") == true)
}

@MainActor @Test(.appPT) func osBotoesExtrasSeguemAsAcoesDeHoje() {
    #expect(AllowCopy.grants(app("restart")) == [.session, .once])
    #expect(AllowCopy.grants(app("work-loop")) == [.always, .once])
    #expect(AllowCopy.grants(app("network")) == [.rule])
    #expect(AllowCopy.grants(app("fab-run")) == [.once])
    #expect(AllowCopy.grants(app("meu-app", kind: .approve)) == [.manifest])
    for c in [app("restart"), app("work-loop"), app("network"), app("fab-run"), app("meu-app", kind: .approve)] {
        let extras = AppCardView.extraActions(c).map { $0 == .always ? AllowScope.always : .session }
        #expect(Array(AllowCopy.grants(c).dropLast()) == extras, "\(c.app)")
    }
}

@MainActor @Test(.appPT) func alcanceDoCartaoDeSandbox() {
    #expect(AllowCopy.reach(lot: false) == "Vale só para este terminal.")
    #expect(AllowCopy.reach(lot: true) == AccessCopy.lotNote)
    #expect(AllowCopy.sandboxTitle("write") == "Acesso para escrever")
    #expect(AllowCopy.times.number(3) == "3 vezes")
    let claude = TerminalRecord(id: UUID(), name: "a", preset: .claude, command: nil, cwd: "/", isShepherd: false)
    #expect(AccessCopy.resumeNote(claude).hasPrefix("Permitir reinicia"))
}

@MainActor @Test(.appPT) func cartaoDaFabricaSeparaAvisos() {
    let c = app("fab-run", call: "⚠ Sem teto\nroda em alpha\n\n⚠ x\u{202E}y")
    let fab = AllowCopy.fabLines(c)
    #expect(fab.warnings == ["Sem teto", "x\\u{202E}y"])
    #expect(fab.lines == ["roda em alpha"])
    #expect(AllowCopy.tier(c) == .danger)
    #expect(AllowCopy.tier(app("fab-run", call: "roda em alpha")) == .attention)
    #expect(AllowCopy.tier(app("network")) == .info)
    #expect(AllowCopy.tier(app("restart")) == .attention)
    #expect(AllowCopy.title(c) == "Ligar a fábrica de software?")
}

@MainActor @Test(.appPT) func tituloDoCartaoPassaPeloShown() {
    #expect(AllowCopy.title(app("x", name: "a\u{202E}b")) == "a\\u{202E}b")
    #expect(AllowCopy.title(app("x", kind: .approve, name: "a\nb")) == "App a\\u{A}b")
    #expect(AllowCopy.title(app("network")) == "Responder no lugar do servidor?")
}
