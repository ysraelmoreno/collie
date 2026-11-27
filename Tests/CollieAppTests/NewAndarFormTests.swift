import Testing
@testable import CollieApp

@Suite(.appPT) struct NewAndarFormTests {
    @Test func slugFoldsAccentsAndSymbols() {
        let f = NewAndarForm(name: "Relatório Mensal!")
        #expect(f.slug == "relatorio-mensal")
        #expect(f.error == nil)
        #expect(f.canSubmit)
    }

    @Test func emptyIsAnError() {
        for name in ["", "   "] {
            let f = NewAndarForm(name: name)
            #expect(f.error != nil)
            #expect(!f.canSubmit)
        }
    }

    @Test func onlySymbolsIsAnError() {
        let f = NewAndarForm(name: "!!! ???")
        #expect(f.slug == "")
        #expect(f.error != nil)
        #expect(!f.canSubmit)
    }

    @Test func longerThan40IsAnError() {
        let f = NewAndarForm(name: String(repeating: "a", count: 41))
        #expect(f.error != nil)
        #expect(!f.canSubmit)
        #expect(NewAndarForm(name: String(repeating: "a", count: 40)).canSubmit)
    }

    @Test func nameTakenInTheRepositoryIsAnError() {
        let f = NewAndarForm(name: "Relatório Mensal", taken: ["relatorio-mensal"])
        #expect(f.error?.contains("relatorio-mensal") == true)
        #expect(!f.canSubmit)
    }

    @Test func validNameCanSubmit() {
        let f = NewAndarForm(name: "bug 42", taken: ["outro"])
        #expect(f.slug == "bug-42")
        #expect(f.canSubmit)
    }

    @Test func explanationNamesTheThreeWays() {
        let e = NewAndarForm.explanation
        #expect(e.contains("andar") && e.contains("agente comum") && e.contains("field"))
    }
}
