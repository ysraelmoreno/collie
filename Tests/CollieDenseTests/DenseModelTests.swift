import Foundation
import Synchronization
import Testing
@testable import CollieDense

/// Ids 0 (`<s>`), one per word (10 + index), 2 (`</s>`).
private struct FakeTokenizer: DenseTokenizer {
    func encode(_ text: String) -> [Int] {
        [0] + text.split(separator: " ").enumerated().map { 10 + $0.offset } + [2]
    }
}

/// Records every call; answers with `reply(ids)`.
private final class FakeBackend: DenseBackend {
    let calls = Mutex<[([Int32], [Int32])]>([])
    let reply: @Sendable ([Int32]) throws -> [Float]
    init(reply: @escaping @Sendable ([Int32]) throws -> [Float] = { ids in
        (0..<DenseModel.dimension).map { Float(($0 % 7) + 1) + Float(ids.reduce(0, +) % 5) }
    }) { self.reply = reply }
    func embed(ids: [Int32], mask: [Int32]) throws -> [Float] {
        calls.withLock { $0.append((ids, mask)) }
        return try reply(ids)
    }
    var last: ([Int32], [Int32])? { calls.withLock { $0.last } }
}

private func words(_ n: Int) -> String { (0..<n).map { "w\($0)" }.joined(separator: " ") }

@Suite struct DenseModelTests {
    @Test func shortTextIsPaddedWithOneAndMaskedWithZero() throws {
        let backend = FakeBackend()
        _ = DenseModel(tokenizer: FakeTokenizer(), backend: backend).embed("a b c")
        let (ids, mask) = try #require(backend.last)
        #expect(ids.count == 256 && mask.count == 256)
        #expect(Array(ids.prefix(5)) == [0, 10, 11, 12, 2])
        #expect(ids.dropFirst(5).allSatisfy { $0 == 1 })
        #expect(Array(mask.prefix(5)) == [1, 1, 1, 1, 1])
        #expect(mask.dropFirst(5).allSatisfy { $0 == 0 })
    }

    @Test func exactLengthIsKeptWhole() throws {
        let backend = FakeBackend()
        _ = DenseModel(tokenizer: FakeTokenizer(), backend: backend).embed(words(254))
        let (ids, mask) = try #require(backend.last)
        #expect(ids.count == 256 && ids.first == 0 && ids.last == 2 && ids[254] == 10 + 253)
        #expect(mask.allSatisfy { $0 == 1 })
    }

    @Test func longTextKeepsFirst255AndTheLastId() throws {
        let backend = FakeBackend()
        _ = DenseModel(tokenizer: FakeTokenizer(), backend: backend).embed(words(400))
        let (ids, mask) = try #require(backend.last)
        #expect(ids.count == 256)
        #expect(ids[0] == 0 && ids[254] == 10 + 253, "the first 255 ids")
        #expect(ids[255] == 2, "the last id, </s>, survives the cut")
        #expect(mask.allSatisfy { $0 == 1 })
    }

    @Test func backendAlwaysGets256() {
        let backend = FakeBackend()
        let model = DenseModel(tokenizer: FakeTokenizer(), backend: backend)
        for text in ["", "one", words(254), words(255), words(1000)] { _ = model.embed(text) }
        let calls = backend.calls.withLock { $0 }
        #expect(calls.count == 5)
        #expect(calls.allSatisfy { $0.0.count == 256 && $0.1.count == 256 })
    }

    @Test func throwingBackendGivesNil() {
        struct Boom: Error {}
        let model = DenseModel(tokenizer: FakeTokenizer(), backend: FakeBackend { _ in throw Boom() })
        #expect(model.embed("a b") == nil)
    }

    @Test func wrongLengthGivesNil() {
        let short = DenseModel(tokenizer: FakeTokenizer(), backend: FakeBackend { _ in [Float](repeating: 1, count: 767) })
        let long = DenseModel(tokenizer: FakeTokenizer(), backend: FakeBackend { _ in [Float](repeating: 1, count: 769) })
        #expect(short.embed("a") == nil)
        #expect(long.embed("a") == nil)
    }

    @Test func nanInfinityOrZeroGivesNil() {
        func model(_ bad: Float) -> DenseModel {
            DenseModel(tokenizer: FakeTokenizer(), backend: FakeBackend { _ in
                var v = [Float](repeating: 1, count: DenseModel.dimension); v[3] = bad; return v
            })
        }
        #expect(model(.nan).embed("a") == nil)
        #expect(model(.infinity).embed("a") == nil)
        let zero = DenseModel(tokenizer: FakeTokenizer(), backend: FakeBackend { _ in [Float](repeating: 0, count: DenseModel.dimension) })
        #expect(zero.embed("a") == nil, "norm 0")
    }

    @Test func outputIsUnitLength() throws {
        let v = try #require(DenseModel(tokenizer: FakeTokenizer(), backend: FakeBackend()).embed("a b c"))
        #expect(v.count == 768)
        let norm = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        #expect(abs(norm - 1) < 1e-5)
    }

    @Test func sameTextSameVector() {
        let model = DenseModel(tokenizer: FakeTokenizer(), backend: FakeBackend())
        #expect(model.embed("the same text") == model.embed("the same text"))
        #expect(model.embed("the same text") != nil)
    }
}
