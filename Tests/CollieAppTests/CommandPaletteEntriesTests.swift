import Testing
import Foundation
import CollieCore
@testable import CollieApp

/// L6: ⌘K reaches what left the screen; each entry is a command that runs its own action.
@MainActor @Suite(.appPT) struct CommandPaletteEntriesTests {
    @Test func everyEntryIsThere() {
        #expect(PaletteEntry.allCases == [.herds, .lots, .factory, .fabs, .memory, .loops, .work, .tour, .whatsNew, .diagnostics])
        let titles = PaletteEntry.allCases.map(\.title)
        #expect(titles == ["Rebanhos…", "Lotes…", "Auto-land do cercado…", "Fábrica de software…", "Memória", "Laços…", "Trabalho", "Tour das funções", "Novidades do Collie", "Diagnóstico"])
    }

    @Test func titlesAreUnique() {
        for lang in [Lang.pt, .en] {
            let titles = L10n.$override.withValue(lang) { PaletteEntry.allCases.map(\.title) }
            #expect(Set(titles).count == titles.count, "\(lang)")
        }
    }

    @Test func groupsPutActionsBeforeGoTo() {
        let p = UUID().uuidString, b = UUID().uuidString
        let ids = ["paddock.\(p)", "terminal", "entry.memory", "paddock.delete", "bay.\(b)", "bay.discard.\(b)", "settings", "bay.new"]
        let commands = ids.map { PaletteCommand(id: $0, title: $0, run: {}) }
        #expect(CommandPalette.grouped(commands).map(\.id)
                == ["terminal", "paddock.delete", "bay.discard.\(b)", "bay.new", "paddock.\(p)", "entry.memory", "bay.\(b)", "settings"])
        #expect(commands.filter(\.danger).map(\.id) == ["paddock.delete", "bay.discard.\(b)"])
        #expect(commands.compactMap(\.shortcut) == ["⌘,"])
    }

    @Test func eachCommandRunsItsEntry() {
        var ran: [PaletteEntry] = []
        let commands = PaletteEntry.commands { e in { ran.append(e) } }
        #expect(Set(commands.map(\.id)).count == PaletteEntry.allCases.count)
        for c in commands { c.run() }
        #expect(ran == PaletteEntry.allCases)
    }

    @Test func theFilterFindsThemByWord() {
        let commands = PaletteEntry.commands { _ in {} }
        for word in ["Rebanhos", "Memória", "Laços", "Tour"] {
            #expect(CommandPalette.filter(commands, word).count == 1, "\(word)")
        }
    }

    @Test func paletaTemFabricaDeSoftware() {
        let commands = PaletteEntry.commands { _ in {} }
        #expect(PaletteEntry.fabs.title == "Fábrica de software…" && PaletteEntry.fabs.rawValue == "fabs")
        #expect(CommandPalette.filter(commands, "software").map(\.id) == ["entry.fabs"])
        #expect(CommandPalette.filter(commands, "Fábrica").map(\.id) == ["entry.fabs"])
    }

    @Test func aLeftOutEntryHasNoCommand() {
        let ids = PaletteEntry.commands(PaletteEntry.allCases.filter { $0 != .factory }) { _ in {} }.map(\.id)
        #expect(!ids.contains("entry.factory") && ids.count == PaletteEntry.allCases.count - 1)
    }
}
