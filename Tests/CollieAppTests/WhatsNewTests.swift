import Foundation
import Testing
@testable import CollieApp

/// "Novidades do Collie": which update opens at launch, the Help menu's lists, the table and `whatsnew.seen`.
/// The clock is a fixed day built from calendar components; nothing adds an interval to a `Date`.
@Suite(.appPT) struct WhatsNewTests {
    private let cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    private func day(_ y: Int, _ m: Int, _ d: Int, hour: Int = 12) -> Date {
        cal.date(from: DateComponents(timeZone: cal.timeZone, year: y, month: m, day: d, hour: hour))!
    }
    private func update(_ v: String, _ y: Int, _ m: Int, _ d: Int) -> WhatsNew.Update {
        WhatsNew.Update(version: v, date: DateComponents(year: y, month: m, day: d),
                        highlights: [WhatsNew.Highlight(id: "h", kind: .new, title: "t", body: "b", symbol: "sparkles")])
    }
    /// 1.6.0 is in the table before its release; 1.5.1 had fixes only (no entry).
    private var table: [WhatsNew.Update] { [update("1.6.0", 2027, 1, 20), update("1.5.0", 2026, 12, 19), update("1.4.0", 2026, 12, 16)] }
    private func state(_ seen: Set<String> = []) -> WhatsNewState { WhatsNewState(table: table, seen: seen) }
    private var now: Date { day(2026, 12, 20) }

    // MARK: launch

    @Test func updateOpensItsEntryOnce() {
        var s = state(["1.4.0"])
        #expect(s.launch(version: "1.5.0", freshInstall: false, now: now, calendar: cal) == .open("1.5.0"))
        s.dismiss("1.5.0")
        #expect(s.launch(version: "1.5.0", freshInstall: false, now: now, calendar: cal) == .none)
    }

    @Test func freshInstallMarksShippedSeenAndOpensNothing() {
        #expect(state().launch(version: "1.5.0", freshInstall: true, now: now, calendar: cal) == .markSeen(["1.5.0", "1.4.0"]))
        #expect(state(["1.5.0", "1.4.0"]).launch(version: "1.5.0", freshInstall: true, now: now, calendar: cal) == .none)
    }

    @Test func skippedVersionsOpenOnlyTheNewest() {
        let s = state()   // 1.3.0 → 1.5.0: never saw 1.4.0 either
        #expect(s.launch(version: "1.5.0", freshInstall: false, now: now, calendar: cal) == .open("1.5.0"))
        #expect(s.earlier(in: "1.5.0").map(\.id) == ["1.4.0"])
    }

    @Test func fixOnlyReleaseOpensNothingNewOnceTheEntryWasSeen() {
        #expect(state(["1.5.0"]).launch(version: "1.5.1", freshInstall: false, now: now, calendar: cal) == .none)
        // 1.4.0 → 1.5.1 directly: 1.5.0's news is still news
        #expect(state(["1.4.0"]).launch(version: "1.5.1", freshInstall: false, now: now, calendar: cal) == .open("1.5.0"))
    }

    @Test func entryForALaterVersionIsNotShipped() {
        #expect(state().latest(in: "1.5.1")?.id == "1.5.0")
        #expect(state().shipped(in: "1.4.0").map(\.id) == ["1.4.0"])
        #expect(state().latest(in: "1.3.9") == nil)
    }

    @Test func dismissIsPerUpdate() {
        var s = state(["1.4.0"]); s.dismiss("1.5.0")
        #expect(s.launch(version: "1.6.0", freshInstall: false, now: day(2027, 1, 21), calendar: cal) == .open("1.6.0"))
    }

    @Test func staleEntryDoesNotOpenByItself() {
        let s = state(["1.4.0"])
        // 1.5.0 is from 2026-12-19: day 90 still opens, day 91 does not (calendar days, any hour)
        #expect(s.launch(version: "1.5.0", freshInstall: false, now: day(2027, 3, 19, hour: 23), calendar: cal) == .open("1.5.0"))
        #expect(s.launch(version: "1.5.0", freshInstall: false, now: day(2027, 3, 20, hour: 0), calendar: cal) == .none)
        #expect(s.latest(in: "1.5.0")?.id == "1.5.0")   // still in the Help menu
    }

    @Test func localBuildOpensNothing() {
        #expect(state().launch(version: "dev", freshInstall: false, now: now, calendar: cal) == .none)
        #expect(state().launch(version: "dev", freshInstall: true, now: now, calendar: cal) == .none)
        #expect(state().latest(in: "dev") == nil)
    }

    @Test func versionOrder() {
        #expect(WhatsNew.compare("1.10.0", "1.9.2") == .orderedDescending)
        #expect(WhatsNew.compare("1.5", "1.5.0") == .orderedSame)
        #expect(WhatsNew.compare("1.4.9", "1.5.0") == .orderedAscending)
        #expect(WhatsNew.compare("dev", "1.5.0") == nil && WhatsNew.compare("1.5.0-beta", "1.5.0") == nil)
    }

    // MARK: table

    @Test func realTableIsNewestFirstAndComplete() {
        let t = WhatsNew.updates
        #expect(!t.isEmpty && Set(t.map(\.id)).count == t.count)
        #expect(zip(t, t.dropFirst()).allSatisfy { WhatsNew.compare($0.version, $1.version) == .orderedDescending })
        for u in t {
            #expect(!u.highlights.isEmpty && Set(u.highlights.map(\.id)).count == u.highlights.count, "\(u.id)")
            #expect(!u.dateText.isEmpty && u.changelogURL.absoluteString.hasSuffix("/v\(u.version)"), "\(u.id)")
            for h in u.highlights { #expect(!h.title.isEmpty && !h.body.isEmpty && (h.art != nil || h.symbol != nil), "\(u.id) \(h.id)") }
        }
        #expect(Set(t[0].highlights.map(\.id)).isSuperset(of: ["factory", "triage", "context", "refs", "rotation", "whatsnew"]))
    }

    // MARK: whatsnew.json (scripts/release-notes.sh --json)

    private func notes(_ json: String) -> WhatsNew.Notes? { WhatsNew.Notes.decode(Data(json.utf8)) }
    private let good = #"{"version":"1.6.0","date":"2027-01-20","changelogURL":"https://x","highlights":[{"title":"Fábrica","body_pt":"Corpo.","title_en":"Factory","body_en":"Body."},{"title":"Só pt","body_pt":"Só."}]}"#

    @Test func notesDecodeIntoAnUpdate() throws {
        let u = try #require(notes(good)?.update)
        #expect(u.id == "1.6.0" && u.date == DateComponents(year: 2027, month: 1, day: 20) && !u.dateText.isEmpty)
        #expect(u.highlights.map(\.title) == ["Fábrica", "Só pt"] && u.highlights.map(\.body) == ["Corpo.", "Só."])
        #expect(Set(u.highlights.map(\.id)).count == 2 && u.highlights.allSatisfy { $0.symbol != nil })
        #expect(u.changelogURL.absoluteString.hasSuffix("/releases/tag/v1.6.0"))
    }

    @Test func notesArtDrawsOrFallsBackToTheSymbol() throws {
        let json = #"{"version":"1.6.0","date":"2027-01-20","highlights":[{"title":"a","body_pt":"b","art":"art 190x150\nbox 1 2 3 4 accent"},{"title":"c","body_pt":"d","art":"squiggle 1 2"}]}"#
        let u = try #require(notes(json)?.update)
        #expect(u.highlights[0].drawing?.ops.count == 1)
        #expect(u.highlights[1].drawing == nil && u.highlights[1].symbol != nil)   // a bad art never breaks the sheet
    }

    @Test func notesIgnoreUnknownFields() {
        #expect(notes(#"{"format":9,"extra":{"a":1},"version":"1.6.0","date":"2027-01-20","highlights":[{"title":"t","body_pt":"b","how":"x"}]}"#) != nil)
    }

    @Test func notesRefuseMissingFieldsAndBadValues() {
        #expect(notes(#"{"date":"2027-01-20","highlights":[{"title":"t","body_pt":"b"}]}"#) == nil)               // no version
        #expect(notes(#"{"version":"1.6.0","highlights":[{"title":"t","body_pt":"b"}]}"#) == nil)                 // no date
        #expect(notes(#"{"version":"1.6.0","date":null,"highlights":[{"title":"t","body_pt":"b"}]}"#) == nil)      // unreleased
        #expect(notes(#"{"version":"1.6.0","date":"2027-01-20"}"#) == nil)                                        // no highlights
        #expect(notes(#"{"version":"1.6.0","date":"2027-01-20","highlights":[]}"#) == nil)
        #expect(notes(#"{"version":"1.6.0","date":"2027-01-20","highlights":[{"title":"t"}]}"#) == nil)           // no body_pt
        #expect(notes(#"{"version":"1.6.0","date":"2027-01-20","highlights":[{"title":"","body_pt":"b"}]}"#) == nil)
        #expect(notes(#"{"version":"Unreleased","date":"2027-01-20","highlights":[{"title":"t","body_pt":"b"}]}"#) == nil)
        for bad in ["2027-02-30", "2027-13-01", "20/01/2027", "2027-1-20", "2027-01-20T10:00:00Z", ""] {
            #expect(notes(#"{"version":"1.6.0","date":"\#(bad)","highlights":[{"title":"t","body_pt":"b"}]}"#) == nil, "\(bad)")
        }
        #expect(notes("not json") == nil && notes("") == nil)
    }

    @Test func notesReplaceTheTableEntryOfTheirVersion() throws {
        let u = try #require(notes(good)?.update)
        let merged = WhatsNew.merge(table.filter { $0.version != "1.6.0" }, u)
        #expect(merged.map(\.id) == ["1.6.0", "1.5.0", "1.4.0"])
        #expect(WhatsNew.merge(table, u).first?.highlights.map(\.title) == ["Fábrica", "Só pt"])   // over the bundled 1.6.0
        #expect(WhatsNew.merge(table, nil) == table)
        // the decoded entry opens like a bundled one, on the injected clock
        let s = WhatsNewState(table: merged, seen: ["1.5.0"])
        #expect(s.launch(version: "1.6.0", freshInstall: false, now: day(2027, 1, 21), calendar: cal) == .open("1.6.0"))
        #expect(s.launch(version: "1.6.0", freshInstall: false, now: day(2027, 4, 21), calendar: cal) == .none)   // day 91
    }

    @Test func realChangelogNotesDecode() throws {
        // what bundle-app.sh would embed for the next release, from the real CHANGELOG's [Unreleased] Highlights
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let p = Process()
        p.executableURL = root.appendingPathComponent("scripts/release-notes.sh")
        p.arguments = ["unreleased", "--json"]
        let out = Pipe(); p.standardOutput = out
        try p.run(); let data = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        try #require(p.terminationStatus == 0)
        // unreleased has no date: the app refuses it until the section gets its version and day
        #expect(WhatsNew.Notes.decode(data) == nil)
        var o = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        o["version"] = "1.6.0"; o["date"] = "2027-01-20"
        let u = try #require(WhatsNew.Notes.decode(JSONSerialization.data(withJSONObject: o))?.update)
        #expect(!u.highlights.isEmpty && u.highlights.allSatisfy { !$0.title.isEmpty && !$0.body.isEmpty })
        // every [art: id] of the section reached the app as source and draws
        let arts = (o["highlights"] as? [[String: Any]] ?? []).filter { $0["art"] != nil }.count
        #expect(arts >= 4 && u.highlights.filter { $0.drawing != nil }.count == arts)
    }

    // MARK: whatsnew.seen

    @Test func seenPersistsInDefaults() throws {
        let name = "WhatsNewTests.\(UUID().uuidString)"
        let d = try #require(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        #expect(WhatsNewSeen.isUnset(d) && WhatsNewSeen.load(d).isEmpty)
        WhatsNewSeen.mark("1.5.0", d); WhatsNewSeen.mark("1.4.0", d); WhatsNewSeen.mark("1.5.0", d)
        #expect(!WhatsNewSeen.isUnset(d))
        #expect(d.stringArray(forKey: WhatsNewSeen.key) == ["1.4.0", "1.5.0"])
        #expect(WhatsNewSeen.load(d) == ["1.4.0", "1.5.0"])
    }
}
