import Testing
@testable import CollieApp

@Suite(.appPT) struct NewBayFormTests {
    @Test func slugFoldsAccentsAndSymbols() {
        let f = NewBayForm(name: "Relatório Mensal!")
        #expect(f.slug == "relatorio-mensal")
        #expect(f.error == nil)
        #expect(f.canSubmit)
    }

    @Test func emptyIsAnError() {
        for name in ["", "   "] {
            let f = NewBayForm(name: name)
            #expect(f.error != nil)
            #expect(!f.canSubmit)
        }
    }

    @Test func onlySymbolsIsAnError() {
        let f = NewBayForm(name: "!!! ???")
        #expect(f.slug == "")
        #expect(f.error != nil)
        #expect(!f.canSubmit)
    }

    @Test func longerThan40IsAnError() {
        let f = NewBayForm(name: String(repeating: "a", count: 41))
        #expect(f.error != nil)
        #expect(!f.canSubmit)
        #expect(NewBayForm(name: String(repeating: "a", count: 40)).canSubmit)
    }

    @Test func nameTakenInTheRepositoryIsAnError() {
        let f = NewBayForm(name: "Relatório Mensal", taken: ["relatorio-mensal"])
        #expect(f.error?.contains("relatorio-mensal") == true)
        #expect(!f.canSubmit)
    }

    @Test func validNameCanSubmit() {
        let f = NewBayForm(name: "bug 42", taken: ["outro"])
        #expect(f.slug == "bug-42")
        #expect(f.canSubmit)
    }

    @Test func explanationNamesTheThreeWays() {
        let e = NewBayForm.explanation
        #expect(e.contains("baia") && e.contains("agente comum") && e.contains("field"))
    }
}
