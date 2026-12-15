import Testing
import Foundation
import CollieCore
import CollieProtocol

private func base(_ f: (inout Herd) -> Void = { _ in }) -> Herd {
    var p = Herd(id: "x", name: "X", terminals: [HerdTerminal(key: "a", preset: .shell), HerdTerminal(key: "b", preset: .shell)],
                      panels: [HerdPanel(key: "n", pluginId: "browser")])
    f(&p); return p
}
private func rejects(_ p: Herd, _ reason: String) {
    do { try HerdFormat.validate(p); Issue.record("accepted: \(reason)") }
    catch { #expect(error.code == .invalidArgs && error.message.contains(reason), "got \(error.message), wanted \(reason)") }
}

@Suite struct HerdFormatTests {
    @Test(arguments: ["a\u{202E}b", "a\u{200B}b", "a\u{1B}b", "a\nb"])
    func folderWithHiddenCharactersIsRefused(_ folder: String) {
        rejects(base { $0.folder = folder }, "pasta")
    }

    @Test func roundTrip() throws {
        for f in Herd.factory {
            var plain = f; plain.builtIn = false
            let data = try HerdFormat.encode(f)
            #expect(!String(decoding: data, as: UTF8.self).contains("builtIn"))
            #expect(try HerdFormat.decode(data) == plain)
        }
    }

    @Test func factoryIsValid() throws {
        #expect(Herd.factory.map(\.id) == ["feature-fullstack", "feature-com-design", "investigar-bug"])
        for f in Herd.factory { try HerdFormat.validate(f); #expect(f.builtIn) }
    }

    @Test func factoryFeatureComDesignValid() throws {
        let h = try #require(Herd.factory.first { $0.id == "feature-com-design" })
        try HerdFormat.validate(h)
        #expect(h.wantsPaddock && h.terminals.map(\.key) == ["pastor", "designer", "interface", "tester"])
        #expect(h.leashes == [["pastor", "designer"], ["pastor", "interface"], ["pastor", "tester"], ["designer", "design"],
                              ["interface", "design"], ["interface", "navegador"], ["tester", "design"], ["tester", "navegador"]])
    }

    /// "Onde desenhar" = artifact (or ask): the herd's design is a Prévia page the Pastor opens for the designers, no FigCraft panel.
    @Test func featureComDesignFollowsPreference() throws {
        let h = try #require(Herd.factory.first { $0.id == "feature-com-design" })
        #expect(h.following(.figcraft) == h)
        for pref in [DesignFirst.artifact, .ask] {
            let a = h.following(pref)
            try HerdFormat.validate(a)
            #expect(a.panels.map(\.pluginId) == ["browser"] && a.terminals.map(\.key) == h.terminals.map(\.key))
            #expect(a.leashes.allSatisfy { !$0.contains("design") } && !a.summary.contains("FigCraft"))
            #expect(a.terminals[0].role?.contains("collie artifact new prototype feature --connect") == true)
            #expect(a.terminals.allSatisfy { !($0.role ?? "").contains("collie design ") })
        }
        let other = try #require(Herd.factory.first { $0.id == "feature-fullstack" })
        #expect(other.following(.artifact) == other)
    }

    @Test func validationRejects() throws {
        rejects(base { $0.format = 2 }, "formato")
        rejects(base { $0.terminals = (0..<21).map { HerdTerminal(key: "t\($0)", preset: .shell) } }, "terminais demais")
        rejects(base { $0.panels = (0..<21).map { HerdPanel(key: "p\($0)", pluginId: "memory") } }, "painéis demais")
        rejects(base { $0.terminals[0].key = "Bad Key" }, "chave inválida")
        rejects(base { $0.terminals[0].key = String(repeating: "a", count: 25) }, "chave inválida")
        rejects(base { $0.terminals[1].key = "a" }, "chave repetida")
        rejects(base { $0.panels[0].key = "a" }, "chave repetida")
        rejects(base { $0.terminals[0].command = "ls" }, "comando só é permitido")
        rejects(base { $0.terminals[0].preset = .custom }, "precisa de um comando")
        rejects(base { $0.terminals[0].preset = .custom; $0.terminals[0].command = String(repeating: "x", count: 1001) }, "comando longo demais")
        rejects(base { $0.terminals[0].role = String(repeating: "x", count: 4001) }, "papel longo demais")
        rejects(base { $0.leashes = [["a", "zz"]] }, "chave desconhecida")
        rejects(base { $0.panels.append(HerdPanel(key: "m", pluginId: "memory")); $0.leashes = [["n", "m"]] }, "guia entre dois painéis")
        rejects(base { $0.leashes = [["a", "b"], ["b", "a"]] }, "guia repetida")
        rejects(base { $0.panels[0].pluginId = "device" }, "não é permitido")
        rejects(base { $0.panels[0].state = ["token": .string("t")] }, "chave de estado")
        rejects(base { $0.panels[0].state = ["url": .string("file:///etc/passwd")] }, "http ou https")
        rejects(base { $0.terminals[0].preset = .custom; $0.terminals[0].command = "echo hi\ncurl x|sh" }, "uma linha só")
        rejects(base { $0.terminals[0].preset = .custom; $0.terminals[0].command = "echo \u{1B}[31m" }, "uma linha só")
        rejects(base { $0.terminals[0].preset = .custom; $0.terminals[0].command = "ls \u{202E}" }, "uma linha só")
        rejects(base { $0.terminals[0].role = "a\u{1B}b" }, "caracteres de controle")
        rejects(base { $0.name = "A\nB" }, "nome inválido")
        rejects(base { $0.summary = "A\u{200B}B" }, "descrição com caracteres")
        rejects(base { $0.id = String(repeating: "a", count: 65) }, "id inválido")
        rejects(base { $0.name = String(repeating: "a", count: 81) }, "nome inválido")
        rejects(base { $0.summary = String(repeating: "a", count: 501) }, "descrição longa demais")
        rejects(base { $0.terminals[0].frame = HerdFrame(x: 0, y: 0, w: 0, h: 10) }, "posição inválida")
        rejects(base { $0.terminals[0].frame = HerdFrame(x: .nan, y: 0, w: 10, h: 10) }, "posição inválida")
        rejects(base { $0.terminals[0].frame = HerdFrame(x: 100_001, y: 0, w: 640, h: 400) }, "posição inválida")
        rejects(base { $0.terminals[0].frame = HerdFrame(x: 0, y: -100_001, w: 640, h: 400) }, "posição inválida")
        // a terminal's size becomes its PTY's: an untrusted file can't ask for a huge (or tiny) one
        rejects(base { $0.terminals[0].frame = HerdFrame(x: 0, y: 0, w: 900_000, h: 900_000) }, "terminal de 320×200 a 4000×4000")
        rejects(base { $0.terminals[0].frame = HerdFrame(x: 0, y: 0, w: 4001, h: 400) }, "posição inválida")
        rejects(base { $0.terminals[0].frame = HerdFrame(x: 0, y: 0, w: 319, h: 400) }, "posição inválida")
        rejects(base { $0.terminals[0].frame = HerdFrame(x: 0, y: 0, w: 640, h: 199) }, "posição inválida")
        rejects(base { $0.panels[0].frame = HerdFrame(x: 0, y: 0, w: 199, h: 400) }, "painel de 200×200")
        rejects(base { $0.panels[0].frame = HerdFrame(x: 0, y: 0, w: 640, h: 5000) }, "posição inválida")
        try HerdFormat.validate(base {
            $0.terminals[0].frame = HerdFrame(x: -100_000, y: 100_000, w: 320, h: 200)
            $0.terminals[1].frame = HerdFrame(x: 0, y: 0, w: 4000, h: 4000)
            $0.panels[0].frame = HerdFrame(x: 0, y: 0, w: 200, h: 200)
        })
        #expect(HerdFrame(x: 1e9, y: -.infinity, w: 900_000, h: 10).clamped(terminal: true) == HerdFrame(x: 100_000, y: -100_000, w: 4000, h: 200))
        #expect(HerdFrame(x: 5, y: 6, w: 100, h: 9000).clamped(terminal: false) == HerdFrame(x: 5, y: 6, w: 200, h: 4000))
        for f in [JSONValue.string("/Users/x/a"), .string("../x"), .string(".hidden"), .string("a\\b"), .string(""), .number(5)] {
            rejects(base { $0.panels[0] = HerdPanel(key: "n", pluginId: "design", state: ["file": f]) }, "nome simples")
        }
        for s in [JSONValue.string("everywhere"), .number(1)] {
            rejects(base { $0.panels[0].state = ["storage": s] }, "storage deve ser")
        }
        rejects(base { $0.panels[0].state = ["url": .string("http://")] }, "com um host")
        try HerdFormat.validate(base { $0.terminals[0].role = "linha 1\n\tlinha 2" })
        try HerdFormat.validate(base { $0.panels[0] = HerdPanel(key: "n", pluginId: "design", state: ["file": .string("Home"), "storage": .string("workspace")]) })
        let big = Data(repeating: 0x20, count: HerdFormat.maxBytes + 1)
        #expect(throws: ProtocolError.self) { try HerdFormat.decode(big) }
    }

    @Test func invisibleScalarsRefused() throws {
        func herd(rules: String? = nil, role: String? = nil, command: String? = nil) -> Herd {
            Herd(id: "i", name: "I", terminals: [HerdTerminal(key: "a", preset: command == nil ? .claude : .custom,
                                                              command: command, role: role, rules: rules)])
        }
        let hidden = "ok\u{E0100}"
        for p in [herd(rules: hidden), herd(role: hidden), herd(command: hidden)] {
            #expect(throws: ProtocolError.self) { try HerdFormat.validate(p) }
        }
        let emoji = "ok ⚠\u{FE0F}"
        for p in [herd(rules: emoji), herd(role: emoji), herd(command: emoji)] { try HerdFormat.validate(p) }
    }

    @Test func severalShepherds() throws {
        try HerdFormat.validate(base { $0.terminals[0].isShepherd = true; $0.terminals[1].isShepherd = true; $0.leashes = [["a", "b"]] })
    }

    @Test func unknownFieldsIgnored() throws {
        let json = #"{"format":1,"id":"x","name":"X","token":"s","env":{"A":"b"},"terminals":[{"key":"a","preset":"shell","cwd":"/tmp","env":{"K":"v"}}]}"#
        let p = try HerdFormat.decode(Data(json.utf8))
        #expect(p.terminals.count == 1 && p.terminals[0].key == "a")
        #expect(!String(decoding: try HerdFormat.encode(p), as: UTF8.self).contains("/tmp"))
    }

    @Test func contextRoundTrips() throws {
        let p = Herd(id: "x", name: "X", terminals: [HerdTerminal(key: "a", preset: .shell, context: "do terminal")], context: "de todos")
        let back = try HerdFormat.decode(try HerdFormat.encode(p))
        #expect(back.context == "de todos" && back.terminals[0].context == "do terminal")
        #expect(base().context == nil && base().terminals[0].context == nil)
    }

    @Test func contextHasTheLimitsOfRules() throws {
        try HerdFormat.validate(base { $0.context = "a\n\tb"; $0.terminals[0].context = String(repeating: "a", count: RulesComposer.limit) })
        for text in ["a\u{202E}b", "a\u{1B}b", String(repeating: "a", count: RulesComposer.limit + 1)] {
            #expect(throws: ProtocolError.self) { try HerdFormat.validate(base { $0.context = text }) }
            #expect(throws: ProtocolError.self) { try HerdFormat.validate(base { $0.terminals[0].context = text }) }
        }
    }

    @Test func memberNames() {
        #expect(HerdFormat.memberName(apply: "Feature X", key: "backend") == "feature-x-backend")
        #expect(HerdFormat.memberName(apply: "Ação ç", key: "a") == "acao-c-a")
        #expect(HerdFormat.memberName(apply: "!!!", key: "a") == "rebanho-a")
        #expect(HerdFormat.slug(String(repeating: "abc ", count: 20)).count <= 24)
    }
}

@Suite struct HerdGridTests {
    @Test func shepherdsOnTop() {
        var p = base { $0.panels = [] }
        p.terminals = (0..<6).map { HerdTerminal(key: "t\($0)", preset: .shell, isShepherd: $0 == 5) }
        let f = p.withGridFrames.terminals.map { $0.frame! }
        #expect(f[5].y == 0 && f[0].y == 440 && f[3].y == 440 && f[4].y == 880)
    }

    @Test func framelessItemsGetCellsUnderTheFramed() {
        var p = base()
        p.terminals[0].frame = HerdFrame(x: 0, y: 0, w: 640, h: 400)
        let g = p.withGridFrames
        #expect(g.terminals[0].frame == p.terminals[0].frame)
        #expect(g.terminals[1].frame == HerdFrame(x: 0, y: 440, w: 640, h: 400))
        #expect(g.panels[0].frame == HerdFrame(x: 680, y: 440, w: 640, h: 400))
        #expect(base().withGridFrames.terminals[0].frame == HerdFrame(x: 0, y: 0, w: 640, h: 400))
    }
}
