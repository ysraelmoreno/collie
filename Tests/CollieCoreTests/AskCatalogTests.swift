import Foundation
import Testing
import CollieCore

struct AskCatalogTests {
    static let world = AskWorld(request: "", repos: ["/r/react", "/r/api"], paddocks: ["old": "/r/api"],
                                terminals: ["dead"])
    static func lower(_ s: String) -> Bool { !s.isEmpty && s == s.lowercased() }

    func create(_ name: String, _ repo: String = "/r/react") -> AskStep {
        AskStep(action: "paddock.create", args: ["name": name, "repo": repo])
    }
    func open(_ paddock: String, _ name: String, preset: String = "claude", task: String = "do it") -> AskStep {
        AskStep(action: "agent.open", args: ["paddock": paddock, "name": name, "preset": preset, "task": task])
    }
    func check(_ steps: [AskStep], request: String = "", validName: (String) -> Bool = AskCatalogTests.lower) -> String? {
        var w = Self.world; w.request = request
        return AskCatalog.validate(AskPlan(steps: steps), w, validName: validName)
    }

    @Test func theShowonPlanPasses() {
        #expect(check([create("front", "/r/react"), create("back", "/r/api"),
                       open("front", "front", task: "X"), open("back", "back", preset: "codex", task: "Y")]) == nil)
    }

    @Test func unknownActionIsRefused() {
        #expect(check([AskStep(action: "paddock.delete", args: ["name": "old"])]) != nil)
    }

    @Test func missingOrEmptyParamIsRefused() {
        var noTask = open("old", "a"); noTask.args["task"] = nil
        #expect(check([noTask]) != nil)
        #expect(check([open("old", "a", task: "  ")]) != nil)
        #expect(check([AskStep(action: "go.to")]) != nil)
        #expect(check([open("old", "a")]) == nil)
    }

    @Test func repoMustBeACandidateOrWrittenInTheRequest() {
        let home = NSHomeDirectory()
        #expect(check([create("a", "/x/y")]) != nil)
        #expect(check([create("a", "/x/y")], request: "use /x/y") == nil)
        #expect(check([create("a", "/x/y")], request: "use /x/y/ please") == nil)
        #expect(check([create("a", "/x/y")], request: "abra \"/x/y\" agora") == nil)
        #expect(check([create("a", "/x/y")], request: "abra o /x/y.") == nil)
        #expect(check([create("a", "\(home)/code/app")], request: "open ~/code/app") == nil)
        // only the whole path counts
        #expect(check([create("a", "/x/y")], request: "use /x/yz") != nil)
        #expect(check([create("a", "/x/y")], request: "use /x/y/z") != nil)
        #expect(check([create("a", "/x/y")], request: "use /x/y.old") != nil)
        #expect(check([create("a", "/x/y")], request: "use /a/x/y") != nil)
        #expect(check([create("a", "/code/app")], request: "use /Users/me/code/app") != nil)
        #expect(check([create("a", home)], request: "open ~/code/app") != nil)
        #expect(check([create("a", "x/y")], request: "use x/y") != nil)
    }

    @Test func takenNamesAreRefused() {
        #expect(check([create("old")]) != nil)                                  // existing paddock
        #expect(check([create("a"), create("a")]) != nil)                       // twice in the plan
        #expect(check([create("OLD")], validName: { _ in true }) != nil)        // without case
        #expect(check([create("NEW")], validName: { _ in true }) == nil)
        #expect(check([create("Bad")]) != nil)                                  // validName refuses
        #expect(check([open("old", "Dead")]) != nil)                            // dead terminal, without case
        #expect(check([open("old", "a"), open("old", "a")]) != nil)
        #expect(check([open("old", "a"), open("old", "b")]) == nil)
    }

    @Test func openNeedsAPaddockThatExistsOrIsCreatedEarlier() {
        #expect(check([open("front", "a"), create("front")]) != nil)
        #expect(check([create("front"), open("front", "a")]) == nil)
        #expect(check([open("old", "a")]) == nil)
        #expect(check([AskStep(action: "go.to", args: ["paddock": "nope"])]) != nil)
        #expect(check([AskStep(action: "go.to", args: ["paddock": "old"])]) == nil)
    }

    @Test func capsAreFourPaddocksAndEightAgents() {
        let four = (1...4).map { create("p\($0)") }
        #expect(check(four) == nil)
        #expect(check(four + [create("p5")]) != nil)
        let eight = (1...8).map { open("old", "a\($0)") }
        #expect(check(eight) == nil)
        #expect(check(eight + [open("old", "a9")]) != nil)
    }

    @Test func presetMustBeKnown() {
        #expect(check([open("old", "a", preset: "shell")]) != nil)
        #expect(check([open("old", "a", preset: "Claude")]) != nil)   // exact: admin.spawn reads the raw value
        #expect(check([open("old", "a", preset: " codex")]) != nil)
        for p in ["claude", "codex", "cursor"] { #expect(check([open("old", "a", preset: p)]) == nil) }
    }

    @Test func schemaListsExactlyTheCatalogIds() throws {
        let json = try JSONSerialization.jsonObject(with: Data(AskCatalog.schema().utf8)) as! [String: Any]
        let props = json["properties"] as! [String: Any]
        let items = (props["steps"] as! [String: Any])["items"] as! [String: Any]
        let action = (items["properties"] as! [String: Any])["action"] as! [String: Any]
        #expect(action["enum"] as! [String] == ["paddock.create", "agent.open", "go.to"])
        #expect(AskCatalog.actions.map(\.id) == ["paddock.create", "agent.open", "go.to"])
        let desc = AskCatalog.describe()
        for id in AskCatalog.actions.map(\.id) { #expect(desc.contains(id)) }
    }

    @Test func stepDecodesFromFlatJSON() throws {
        let step = try JSONDecoder().decode(AskStep.self, from: Data(#"{"action":"go.to","paddock":"old"}"#.utf8))
        #expect(step.action == "go.to")
        #expect(step.args == ["paddock": "old"])
        let back = try JSONDecoder().decode(AskStep.self, from: JSONEncoder().encode(step))
        #expect(back == step)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(AskStep.self, from: Data(#"{"paddock":"old"}"#.utf8)) }
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(AskPlan.self, from: Data(#"{"steps":[{"action":"go.to","paddock":3}]}"#.utf8))
        }
    }

    @Test func aPlanWithAQuestionSkipsValidation() {
        let plan = AskPlan(steps: [AskStep(action: "paddock.delete")], question: "Qual repositório?")
        #expect(AskCatalog.validate(plan, Self.world, validName: Self.lower) == nil)
    }
}
