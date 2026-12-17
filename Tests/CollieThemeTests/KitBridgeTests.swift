import Foundation
import SwiftUI
import Testing
import CollieCore
import CollieTheme

@Suite(.themePT) struct KitBridgeTests {
    @MainActor @Test func tomDaTagViraFaixaDoChip() {
        let tiers = CollieTag.Tone.allCases.map(\.tier)
        #expect(tiers == [.neutral, .accent, .attention, .info, .danger], "\(tiers)")
        #expect(Set(tiers) == Set(CollieTier.allCases), "\(tiers)")
        for p in [Palette.dark, .light] {
            #expect(p[keyPath: CollieTag.Tone.secondary.tier.paletteKey] == p.secondary)
            #expect(p[keyPath: CollieTag.Tone.accent.tier.paletteKey] == p.accent)
        }
    }

    @MainActor @Test func faixaDeDestaqueTemCorSimboloEFala() {
        #expect(Palette.dark[keyPath: CollieTier.accent.paletteKey] == Palette.dark.accent)
        #expect(CollieTier.accent.spoken == "destaque", "\(CollieTier.accent.spoken)")
        #expect(CollieTier.accent.symbol == "sparkle", "\(CollieTier.accent.symbol)")
        #expect(CollieChip.spoken("Pastor", .accent) == "Pastor, destaque", "\(CollieChip.spoken("Pastor", .accent))")
        L10n.$override.withValue(.en) {
            #expect(CollieTier.accent.spoken == "highlight", "\(CollieTier.accent.spoken)")
        }
    }

    @MainActor @Test func iconesNovosNoMapa() {
        let added: [(CollieIcon, String)] = [(.minus, "minus"), (.clear, "xmark.circle.fill"), (.info, "info.circle"),
                                             (.more, "ellipsis.circle"), (.fullscreen, "arrow.up.left.and.arrow.down.right"),
                                             (.exitFullscreen, "arrow.down.right.and.arrow.up.left"), (.map, "map"),
                                             (.zoomIn, "plus.magnifyingglass"), (.zoomOut, "minus.magnifyingglass")]
        for (icon, symbol) in added {
            #expect(icon.symbol == symbol, "\(icon): \(icon.symbol)")
            #expect(!icon.keepsText, "\(icon)")
            #expect(CollieIconButton(icon, help: icon.label) {} != nil, "\(icon)")
            for lang in [Lang.pt, .en] {
                L10n.$override.withValue(lang) {
                    #expect(!icon.label.trimmingCharacters(in: .whitespaces).isEmpty, "\(lang) \(icon)")
                }
            }
        }
        #expect(CollieIcon.minus.label == "Minimizar", "\(CollieIcon.minus.label)")
    }

    @Test func pluralDosSubstantivosDoApp() {
        #expect(CollieNoun.herd.count(1) == "1 rebanho", "\(CollieNoun.herd.count(1))")
        #expect(CollieNoun.herd.count(3) == "3 rebanhos", "\(CollieNoun.herd.count(3))")
        #expect(CollieNoun.file.number(1) == "1 arquivo", "\(CollieNoun.file.number(1))")
        #expect(CollieNoun.panel.count(2) == "2 painéis", "\(CollieNoun.panel.count(2))")
        #expect(CollieNoun.bay.count(0) == "Nenhuma baia", "\(CollieNoun.bay.count(0))")
        L10n.$override.withValue(.en) {
            #expect(CollieNoun.herd.count(1) == "1 herd", "\(CollieNoun.herd.count(1))")
            #expect(CollieNoun.memory.count(2) == "2 memories", "\(CollieNoun.memory.count(2))")
            #expect(CollieNoun.agent.count(0) == "No agents", "\(CollieNoun.agent.count(0))")
        }
    }

    @Test func todoSubstantivoTemUmMuitosENenhum() {
        for lang in [Lang.pt, .en] {
            L10n.$override.withValue(lang) {
                let nouns = CollieNoun.shared
                #expect(Set(nouns.map { $0.word(1) }).count == nouns.count, "\(lang): \(nouns.map { $0.word(1) })")
                for n in nouns {
                    #expect(n.word(1) != n.word(2), "\(lang): \(n.word(1))")
                    #expect(!n.none.isEmpty && n.count(0) == n.none, "\(lang): \(n.none)")
                    #expect(n.number(0) == "0 \(n.word(0))", "\(lang): \(n.number(0))")
                }
            }
        }
    }

    @Test func subtituloQueRepeteOTituloSai() {
        #expect(CollieCopy.subtitle(nil, under: "Rebanhos") == nil)
        #expect(CollieCopy.subtitle("  ", under: "Rebanhos") == nil)
        #expect(CollieCopy.subtitle("rebanhos", under: "Rebanhos") == nil)
        #expect(CollieCopy.subtitle("Preferencias", under: "Preferências") == nil)
        #expect(CollieCopy.subtitle("3 rebanhos", under: "Rebanhos") == "3 rebanhos")
    }

    @Test func escalasSobemSemRepetir() {
        let space = CollieSpace.all.map { $0.value }
        #expect(space == space.sorted() && Set(space).count == space.count, "\(space)")
        #expect(CollieSpace.ml == 10 && space.contains(10), "\(space)")
        let radius = CollieRadius.all.map { $0.value }
        #expect(radius == radius.sorted() && Set(radius).count == radius.count, "\(radius)")
        #expect(CollieRadius.row == 8 && CollieRadius.field == 10, "\(radius)")
    }

    @Test func estilosDeTextoNovos() {
        #expect(CollieTextStyle.sheetTitle == .heading)
        let shape = { (s: CollieTextStyle) in "\(s.family.rawValue) \(Int(s.size)) \(s.weightName)" }
        #expect(shape(.micro) == "mono 10 regular", "\(shape(.micro))")
        #expect(shape(.footnote) == "ui 11 regular", "\(shape(.footnote))")
        #expect(shape(.small) == "ui 12 regular", "\(shape(.small))")
        #expect(shape(.itemTitle) == "ui 14 semibold", "\(shape(.itemTitle))")
        let combos = CollieTextStyle.allCases.map { "\(shape($0)) \($0.kerning)" }
        #expect(Set(combos).count == combos.count, "\(combos)")
    }

    @Test func densidadeVemDoControlSize() {
        #expect(CollieDensity(.small) == .compact && CollieDensity(.mini) == .compact, "\(CollieDensity(.small))")
        #expect(CollieDensity(.regular) == .regular && CollieDensity(.large) == .regular, "\(CollieDensity(.large))")
        #expect(CollieDensity.regular.iconSize == CollieDensity.compact.iconSize)
        #expect(CollieDensity.compact.controlHeight < CollieDensity.regular.controlHeight)
    }

    @Test func tokensTrazemAsNovidades() {
        let vars = CollieTokens.variables()
        let value = { (name: String) -> CollieTokens.Variable? in vars.first { $0.name == name } }
        #expect(value("space/ml")?.light == .number(10), "\(String(describing: value("space/ml")))")
        #expect(value("radius/row")?.light == .number(8), "\(String(describing: value("radius/row")))")
        #expect(value("type/itemTitle")?.light == .number(14), "\(String(describing: value("type/itemTitle")))")
        let accent = value("tier/accent")
        #expect(accent?.light == .string(Palette.light.accent.hexString) && accent?.dark == .string(Palette.dark.accent.hexString),
                "\(String(describing: accent))")
        let doc = CollieTokens.documentText
        for icon in ["minus", "clear", "info", "more", "fullscreen", "map"] {
            #expect(doc.contains("\"action\": \"\(icon)\""), "\(icon)")
        }
    }
}
