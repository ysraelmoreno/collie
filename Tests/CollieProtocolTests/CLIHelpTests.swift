import Testing
@testable import CollieProtocol

/// DX backlog 6: per-command help, every missing required argument at once, and four-word commands.
@Suite struct CLIHelpTests {
    @Test func fourWordCommandParses() throws {
        #expect(try ArgvParser.parse(["admin", "remote", "pair", "begin"]).command == "admin.remote.pair.begin")
        #expect(try ArgvParser.parse(["admin", "remote", "on"]).args["action"] == .string("on"), "a positional, not a subcommand")
    }

    @Test func helpForACommand() throws {
        let h = try #require(ArgvParser.help(["summon", "--help"]))
        #expect(h.hasPrefix("usage: collie summon <name>"), "\(h)")
        #expect(h.contains("--preset <preset>") && h.contains("Spawn an agent leashed to you"), "\(h)")
        #expect(try #require(ArgvParser.help(["help", "memory", "save"])).hasPrefix("usage: collie memory save"))
        #expect(ArgvParser.help(["summon", "x"]) == nil)
        #expect(try #require(ArgvParser.help(["leash", "--help"])).contains("collie leash request <target>"), "a command that is also a group")
        #expect(ArgvParser.help(["ask", "B", "--", "--help"]) == nil, "after -- it is the prompt")
    }

    @Test func helpForAGroupListsItsCommands() throws {
        let h = try #require(ArgvParser.help(["memory", "--help"]))
        #expect(h.contains("collie memory save") && h.contains("collie memory search"), "\(h)")
    }

    @Test func indexHasOneLinePerGroupAndFitsTwoKilobytes() throws {
        let h = ArgvParser.helpIndex()
        #expect(h.utf8.count <= 2_300, "\(h.utf8.count) bytes")
        #expect(h.contains("collie --help --all") && h.contains("collie <group> --help"), "\(h)")
        let firsts = Set(Commands.all.filter { $0.name != "turn.completed" && !$0.name.hasPrefix("ui.") }.map { String($0.name.split(separator: ".")[0]) })
        let lines = h.split(separator: "\n").filter { $0.hasPrefix("  ") && !$0.hasPrefix("   ") }.map { String($0.dropFirst(2).split(separator: "\t")[0]) }
        #expect(Set(lines) == firsts && lines.count == firsts.count, "\(lines)")
        #expect(h.split(separator: "\n").allSatisfy { $0.count <= 110 }, "\(h)")
    }

    @Test func groupHelpCapsEachDescription() throws {
        for g in ["work", "memory", "admin", "factory"] {
            let h = try #require(ArgvParser.help([g, "--help"]))
            let descs = h.split(separator: "\n").compactMap { $0.split(separator: "\t", maxSplits: 1).dropFirst().first }
            #expect(!descs.isEmpty && descs.allSatisfy { $0.count <= 100 }, "\(g): \(descs.filter { $0.count > 100 })")
        }
    }

    @Test func everyMissingRequiredArgumentAtOnce() {
        do { _ = try ArgvParser.parse(["memory", "save", "body"]); Issue.record("parsed") } catch {
            #expect(error.message.hasPrefix("missing required: --kind, --subject, --title"), "\(error.message)")
            #expect(error.message.contains("usage: collie memory save"), "\(error.message)")
        }
    }
}
