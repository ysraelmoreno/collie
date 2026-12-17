import Testing
import Foundation
import CollieCore
@testable import CollieApp

private func card(_ app: String, kind: AppCard.Kind = .confirm) -> AppCard {
    AppCard(kind: kind, paddock: UUID(), paddockName: "feat", app: app, name: app, base: nil, call: "x", by: nil)
}

@MainActor @Test func fabRunNaoTemSempreNemSessao() {
    #expect(AppCardView.extraActions(card("fab-run")).isEmpty)
    #expect(AppCardView.extraActions(card("fab-discover")).isEmpty)
}

@MainActor @Test func cartoesDaFabricaNaoTemSessao() {
    for app in ["fab-human", "fab-ask", "fab-run"] {
        let extras = AppCardView.extraActions(card(app))
        #expect(extras.isEmpty, "\(app): \(extras)")
    }
}

@MainActor @Test func outrosCartoesMantemSuasAcoes() {
    #expect(AppCardView.extraActions(card("work-loop")) == [.always])
    #expect(AppCardView.extraActions(card("restart")) == [.session])
    #expect(AppCardView.extraActions(card("network")).isEmpty)
    #expect(AppCardView.extraActions(card("meu-app", kind: .approve)).isEmpty)
}

@MainActor @Test func linhaDoNoAbreOCartaoCompletoDaFabrica() {
    for app in ["fab-run", "fab-ask", "fab-human", "fab-discover"] {
        #expect(!AppRequestRow.inline(card(app)), "\(app)")
    }
    #expect(AppRequestRow.inline(card("restart")), "restart")
    #expect(AppRequestRow.inline(card("work-loop")), "work-loop")
    #expect(!AppRequestRow.inline(card("meu-app", kind: .approve)), "approve")
}
