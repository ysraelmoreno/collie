import Testing
import CollieCore
import CollieTheme
@testable import ColliePlugins

@Suite(.pt) struct FabSheetCopyTests {
    @Test func rodapeComPluralEVazio() {
        #expect(FabSheetCopy.footer(count: 1, error: nil) == "1 fábrica", "\(FabSheetCopy.footer(count: 1, error: nil))")
        #expect(FabSheetCopy.footer(count: 3, error: nil) == "3 fábricas", "\(FabSheetCopy.footer(count: 3, error: nil))")
        #expect(FabSheetCopy.footer(count: 0, error: nil) == "", "\(FabSheetCopy.footer(count: 0, error: nil))")
        #expect(FabSheetCopy.footer(count: 2, error: "falhou\u{202E}x") == "falhou x", "\(FabSheetCopy.footer(count: 2, error: "falhou\u{202E}x"))")
        #expect(CollieNoun.factory.none == "Nenhuma fábrica ainda", "\(CollieNoun.factory.none)")
    }

    @Test func formaDoFluxoComPlural() {
        #expect(FabSheetCopy.shape(steps: 6, lanes: 3) == "6 passos · 3 etapas", "\(FabSheetCopy.shape(steps: 6, lanes: 3))")
        #expect(FabSheetCopy.shape(steps: 1, lanes: 1) == "1 passo · 1 etapa", "\(FabSheetCopy.shape(steps: 1, lanes: 1))")
        let s = FabSheetCopy.editorSummary(steps: 2, errors: 1, warnings: 0)
        #expect(s == "2 passos · 1 erro · 0 avisos", "\(s)")
    }

    @Test func etapasIguaisDizemUmaVez() {
        let same = FabDoc(name: "f", lanes: [FabLane(id: "a"), FabLane(id: "b"), FabLane(id: "c")])
        let captions = FabSheetCopy.laneCaptions(same)
        #expect(captions == ["a": "todas: sem time · 1 por vez"], "\(captions)")
    }

    @Test func etapasDiferentesDizemCadaUma() {
        let mixed = FabDoc(name: "f", lanes: [FabLane(id: "a"), FabLane(id: "b", herd: "revisores", wip: 2)])
        let captions = FabSheetCopy.laneCaptions(mixed)
        #expect(captions == ["a": "sem time · 1 por vez", "b": "revisores · 2 por vez"], "\(captions)")
        let one = FabSheetCopy.laneCaptions(FabDoc(name: "f", lanes: [FabLane(id: "a")]))
        #expect(one == ["a": "sem time · 1 por vez"], "\(one)")
    }

    @Test func nomeDeTimeDeForaPassaPeloFiltro() {
        let doc = FabDoc(name: "f", lanes: [FabLane(id: "a", herd: "x\u{202E}y"), FabLane(id: "b")])
        #expect(FabSheetCopy.laneCaptions(doc)["a"] == "x y · 1 por vez", "\(FabSheetCopy.laneCaptions(doc))")
    }

    @Test func piorCasoSemTetoFicaVermelho() {
        let none = FabSheetCopy.worstCase(nil)
        #expect(none.text == "sem teto de terminais" && none.tier == .danger, "\(none)")
        let some = FabSheetCopy.worstCase(4)
        let tierIsNil = some.tier == nil
        #expect(some.text == "4 terminais ao mesmo tempo", "\(some)")
        #expect(tierIsNil, "\(some)")
        #expect(!FabSheetCopy.noLimitHelp.isEmpty)
    }

    @Test func inglesComPlural() {
        L10n.$override.withValue(.en) {
            #expect(FabSheetCopy.footer(count: 1, error: nil) == "1 factory", "\(FabSheetCopy.footer(count: 1, error: nil))")
            #expect(FabSheetCopy.shape(steps: 6, lanes: 1) == "6 steps · 1 lane", "\(FabSheetCopy.shape(steps: 6, lanes: 1))")
            #expect(CollieNoun.factory.none == "No factories yet", "\(CollieNoun.factory.none)")
            let same = FabDoc(name: "f", lanes: [FabLane(id: "a"), FabLane(id: "b")])
            #expect(FabSheetCopy.laneCaptions(same) == ["a": "all lanes: no team · 1 at a time"], "\(FabSheetCopy.laneCaptions(same))")
        }
    }
}
