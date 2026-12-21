import Foundation

extension TaskPacket {
    /// What a loop attempt's memory retrieval is asked: the task's title and its check command, read back from the packet's
    /// goal and check sections (the gate and every boilerplate line are left out). nil when `packet` is not a packet or has
    /// neither a title nor a check: the caller keeps the prompt. Pure; a title is capped at 200 bytes, the check at 300.
    public static func retrievalQuery(_ packet: String) -> String? {
        let lines = packet.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let first = lines.first,
              let m = first.firstMatch(of: /^(?:Tarefa|Task) "(.*)", (?:tentativa|attempt) \d+ (?:de|of) \d+/) else { return nil }
        let title = String(m.1).trimmingCharacters(in: .whitespacesAndNewlines)
        var check: [String] = []
        let marks = ["e só ele decide se a tarefa passou:", "only it decides whether the task passed:"]
        if let i = lines.firstIndex(where: { l in marks.contains { l.hasSuffix($0) } }) {
            let gate = ["e depois este portão:", "and then this gate:"]
            for l in lines[(i + 1)...] {
                if l.isEmpty || gate.contains(l) { break }
                check.append(l)
            }
        }
        let c = check.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = [ContextBudget.cut(title, maxBytes: 200), ContextBudget.cut(c, maxBytes: 300)].filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}
