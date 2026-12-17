import Foundation
import SwiftUI
import Testing
import CollieCore
import CollieTheme

private let factory = CollieNoun(pt: "fábrica", "fábricas", none: "Nenhuma fábrica ainda",
                                 en: "factory", "factories", none: "No factories yet")

@Suite(.themeEN) struct DesignSystemEnglishTests {
    @Test func pluralAndEmpty() {
        #expect(factory.count(0) == "No factories yet", "\(factory.count(0))")
        #expect(factory.count(1) == "1 factory", "\(factory.count(1))")
        #expect(factory.count(2) == "2 factories", "\(factory.count(2))")
        #expect(factory.number(0) == "0 factories", "\(factory.number(0))")
        #expect(factory.none == "No factories yet", "\(factory.none)")
    }

    @Test func iconLabelsAreEnglish() {
        #expect(CollieIcon.new.label == "New" && CollieIcon.close.label == "Close", "\(CollieIcon.new.label) \(CollieIcon.close.label)")
    }

    @MainActor @Test func tiersSpeakEnglish() {
        #expect(CollieChip.spoken("no limit", .danger) == "no limit, danger", "\(CollieChip.spoken("no limit", .danger))")
        #expect(CollieChip.spoken("off", .neutral) == "off", "\(CollieChip.spoken("off", .neutral))")
        let banner = CollieBanner<EmptyView>.spoken(.attention, "Waiting", "The card is in the app.")
        #expect(banner == "needs care, Waiting, The card is in the app.", "\(banner)")
    }
}

@Suite(.themePT) struct DesignSystemTests {
    @Test func pluralEmPortugues() {
        #expect(factory.count(0) == "Nenhuma fábrica ainda", "\(factory.count(0))")
        #expect(factory.count(1) == "1 fábrica", "\(factory.count(1))")
        #expect(factory.count(7) == "7 fábricas", "\(factory.count(7))")
    }

    @Test func cadaIconeTemSimboloERotulo() {
        for lang in [Lang.pt, .en] {
            L10n.$override.withValue(lang) {
                let labels = CollieIcon.allCases.map(\.label)
                #expect(labels.allSatisfy { !$0.trimmingCharacters(in: .whitespaces).isEmpty }, "\(lang): \(labels)")
                #expect(Set(labels).count == labels.count, "\(lang): \(labels)")
            }
        }
        let symbols = CollieIcon.allCases.map(\.symbol)
        #expect(symbols.allSatisfy { !$0.isEmpty }, "\(symbols)")
        let shared = [[CollieIcon.turnOn, .resume], [.close, .deny]].map { Set($0.map(\.symbol)) }
        #expect(shared.allSatisfy { $0.count == 1 }, "\(shared)")
        let others = CollieIcon.allCases.filter { ![CollieIcon.resume, .deny].contains($0) }.map(\.symbol)
        #expect(Set(others).count == others.count, "\(others)")
    }

    @Test func permissaoEIrreversivelMantemTexto() {
        let kept = CollieIcon.allCases.filter { $0.keepsText }
        #expect(Set(kept) == [.allow, .deny, .delete], "\(kept)")
    }

    @MainActor @Test func botaoSoIconeExigeRotuloEDica() {
        #expect(CollieIconButton(symbol: "plus", label: "", help: "Novo") {} == nil)
        #expect(CollieIconButton(symbol: "plus", label: "  ", help: "Novo") {} == nil)
        #expect(CollieIconButton(symbol: "plus", label: "Novo", help: "") {} == nil)
        #expect(CollieIconButton(symbol: "", label: "Novo", help: "Novo") {} == nil)
        #expect(CollieIconButton(.delete, help: "Apagar") {} == nil)
        #expect(CollieIconButton(.allow, help: "Permitir") {} == nil)
        let ok = CollieIconButton(.edit, help: "Editar o fluxo") {}
        #expect(ok?.label == "Editar" && ok?.symbol == "pencil" && ok?.help == "Editar o fluxo", "\(String(describing: ok?.label))")
    }

    @MainActor @Test func todoBotaoSoIconeDoMapaTemRotulo() {
        for icon in CollieIcon.allCases where !icon.keepsText {
            let b = CollieIconButton(icon, help: icon.label) {}
            #expect(b != nil && b?.label.isEmpty == false, "\(icon)")
        }
    }

    @MainActor @Test func faixasTemSimboloEFalaDistintos() {
        let risky = CollieTier.allCases.filter { $0 != .neutral }
        #expect(Set(CollieTier.allCases.map(\.symbol)).count == CollieTier.allCases.count, "\(CollieTier.allCases.map(\.symbol))")
        #expect(Set(risky.map(\.spoken)).count == risky.count && risky.allSatisfy { !$0.spoken.isEmpty }, "\(risky.map(\.spoken))")
        #expect(CollieTier.neutral.spoken.isEmpty)
        #expect(CollieChip.spoken("sem limite", .danger) == "sem limite, perigo", "\(CollieChip.spoken("sem limite", .danger))")
        let banner = CollieBanner<EmptyView>.spoken(.info, "Rodando", nil)
        #expect(banner == "informação, Rodando", "\(banner)")
    }

    @Test func densidadeUnica() {
        #expect(CollieDensity.regular.controlSize == .regular && CollieDensity.compact.controlSize == .small)
        #expect(CollieDensity.regular.controlHeight > CollieDensity.compact.controlHeight)
    }
}
