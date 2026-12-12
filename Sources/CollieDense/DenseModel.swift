import CoreML
import Dispatch
import Foundation
import Synchronization
import Tokenizers

/// Text to token ids, with `<s>` first and `</s>` last.
public protocol DenseTokenizer: Sendable { func encode(_ text: String) -> [Int] }

/// Fixed-length ids and mask to one embedding.
public protocol DenseBackend: Sendable { func embed(ids: [Int32], mask: [Int32]) throws -> [Float] }

/// The dense embedder (design 2026-12-12 §3): text to a unit vector of `dimension` floats, always fed `inputLength` tokens.
public final class DenseModel: Sendable {
    public static let inputLength = 256, dimension = 768, padId: Int32 = 1
    let tokenizer: any DenseTokenizer
    let backend: any DenseBackend

    public init(tokenizer: any DenseTokenizer, backend: any DenseBackend) {
        self.tokenizer = tokenizer
        self.backend = backend
    }

    /// nil: the backend failed or gave an invalid vector.
    public func embed(_ text: String) -> [Float]? {
        var ids = tokenizer.encode(text).map { Int32(truncatingIfNeeded: $0) }
        let n = Self.inputLength
        // too long: the first n-1 and the last (`</s>`), as Hugging Face truncates
        if ids.count > n, let last = ids.last { ids = Array(ids.prefix(n - 1)) + [last] }
        let mask = [Int32](repeating: 1, count: ids.count) + [Int32](repeating: 0, count: n - ids.count)
        ids += [Int32](repeating: Self.padId, count: n - ids.count)
        guard let v = try? backend.embed(ids: ids, mask: mask), v.count == Self.dimension, v.allSatisfy(\.isFinite) else { return nil }
        let norm = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard norm > 0, norm.isFinite else { return nil }
        return v.map { $0 / norm }
    }

    /// `dir` holds `model.mlpackage` and `tokenizer/`. The package is compiled once to `model.mlmodelc` beside it.
    public static func load(from dir: URL) throws -> DenseModel {
        // ponytail: the tokenizer and Core ML loaders are async, the store's loader (d3) is sync: one Task, blocked on.
        // Callers load off the cooperative pool (a background load); calling this from an actor would park one of its threads.
        let box = LoadBox()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            let result: Result<DenseModel, any Error>
            do { result = .success(try await loadAsync(from: dir)) } catch { result = .failure(error) }
            box.result.withLock { $0 = result }
            done.signal()
        }
        done.wait()
        guard let result = box.result.withLock({ $0 }) else { throw CocoaError(.featureUnsupported) }
        return try result.get()
    }

    static func loadAsync(from dir: URL) async throws -> DenseModel {
        let tokenizer = try await AutoTokenizer.from(modelFolder: dir.appending(path: "tokenizer"))
        let compiled = dir.appending(path: "model.mlmodelc")
        if !FileManager.default.fileExists(atPath: compiled.path) {
            let temp = try await MLModel.compileModel(at: dir.appending(path: "model.mlpackage"))
            try FileManager.default.moveItem(at: temp, to: compiled)
        }
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndGPU
        let model = try await MLModel.load(contentsOf: compiled, configuration: config)
        return DenseModel(tokenizer: HFTokenizer(base: tokenizer), backend: CoreMLBackend(model: model))
    }
}

private final class LoadBox: Sendable {
    let result = Mutex<Result<DenseModel, any Error>?>(nil)
}

struct HFTokenizer: DenseTokenizer {
    let base: any Tokenizer
    func encode(_ text: String) -> [Int] { base.encode(text: text) }
}

/// Core ML: `input_ids` and `attention_mask` (int32, [1, n]) to `embedding`.
final class CoreMLBackend: DenseBackend {
    // ponytail: one prediction at a time; a pool of models if recall ever needs parallel queries
    private let model: Mutex<MLModel>

    init(model: sending MLModel) { self.model = Mutex(model) }

    func embed(ids: [Int32], mask: [Int32]) throws -> [Float] {
        try model.withLock { model in
            // the input is built inside the lock: a non-Sendable value made outside would tie the model to the caller
            let input = try Self.input(ids: ids, mask: mask)
            guard let out = try model.prediction(from: input).featureValue(for: "embedding")?.multiArrayValue else {
                throw CocoaError(.coderValueNotFound)
            }
            return (0..<out.count).map { out[$0].floatValue }
        }
    }

    private static func input(ids: [Int32], mask: [Int32]) throws -> MLDictionaryFeatureProvider {
        let shape = [1, NSNumber(value: ids.count)]
        let idsArray = try MLMultiArray(shape: shape, dataType: .int32)
        let maskArray = try MLMultiArray(shape: shape, dataType: .int32)
        for i in ids.indices {
            idsArray[i] = NSNumber(value: ids[i])
            maskArray[i] = NSNumber(value: mask[i])
        }
        return try MLDictionaryFeatureProvider(dictionary: ["input_ids": idsArray, "attention_mask": maskArray])
    }
}
