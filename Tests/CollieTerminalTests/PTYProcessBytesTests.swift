import Foundation
import Testing
@testable import CollieTerminal

@Suite struct PTYProcessBytesTests {
    @Test func outputBytesSumsWhatOnOutputReceived() async throws {
        let box = ByteBox()
        let p = try PTYProcess(spec: LaunchSpec(executable: "/usr/bin/printf", arguments: ["hello"], environment: [:], cwd: "/tmp"),
                               scrollback: ScrollbackBuffer(spillURL: nil))
        p.onOutput = { box.add($0.count) }
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
            let once = Once(k); p.onExit = { _ in once.fire() }
        }
        #expect(box.total == 5)
        #expect(p.outputBytes == 5)
    }

    @Test func startsAtZero() throws {
        let p = try PTYProcess(spec: LaunchSpec(executable: "/bin/cat", arguments: [], environment: [:], cwd: "/tmp"),
                               scrollback: ScrollbackBuffer(spillURL: nil))
        defer { p.terminate() }
        #expect(p.outputBytes == 0)
    }
}

private final class ByteBox: @unchecked Sendable {
    private let l = NSLock(); private var n = 0
    func add(_ k: Int) { l.withLock { n += k } }
    var total: Int { l.withLock { n } }
}
private final class Once: @unchecked Sendable {
    private let l = NSLock(); private var k: CheckedContinuation<Void, Never>?
    init(_ k: CheckedContinuation<Void, Never>) { self.k = k }
    func fire() { l.withLock { let c = k; k = nil; return c }?.resume() }
}
