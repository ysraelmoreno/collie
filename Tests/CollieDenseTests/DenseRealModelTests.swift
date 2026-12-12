import Foundation
import Testing
@testable import CollieDense

private let modelDir = ProcessInfo.processInfo.environment["COLLIE_DENSE_MODEL"]

/// The real model, only on the owner's disk: COLLIE_DENSE_MODEL is a folder with model.mlpackage and tokenizer/.
@Suite(.enabled(if: modelDir != nil, "set COLLIE_DENSE_MODEL to a folder with model.mlpackage and tokenizer/"))
struct DenseRealModelTests {
    @Test func paraphraseIsCloserThanAnUnrelatedText() throws {
        let model = try DenseModel.load(from: URL(fileURLWithPath: try #require(modelDir)))
        let a = try #require(model.embed("How do I reset my password?"))
        let b = try #require(model.embed("I forgot my password, how can I change it?"))
        let c = try #require(model.embed("The tomato soup needs more salt."))
        #expect(a.count == 768)
        #expect(abs(a.reduce(0) { $0 + $1 * $1 }.squareRoot() - 1) < 1e-3)
        func cos(_ x: [Float], _ y: [Float]) -> Float { zip(x, y).reduce(0) { $0 + $1.0 * $1.1 } }
        #expect(cos(a, b) > cos(a, c))
    }
}
