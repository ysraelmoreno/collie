import Foundation
import CollieCore
import CollieProtocol

struct BayRef: Codable, Sendable, Equatable {
    var id: UUID
    var name: String
    var path: String
    var starter: UUID?
}

enum TaskOutcome: Sendable, Equatable {
    case passed
    case failed(String)
    case blocked(String)
}

struct CheckOutcome: Sendable, Equatable {
    var passed: Bool
    var output: String
}

protocol FabHost: Sendable {
    func openBay(item: FabItem, flow: String, existing: BayRef?) async throws(ProtocolError) -> BayRef
    func runTask(_ step: FabStep, bay: BayRef, spec: String, failure: String?) async -> TaskOutcome
    func check(_ cmd: String, bay: BayRef, timeout: Duration) async -> CheckOutcome
    func closeBay(_ bay: BayRef) async
    func now() -> Date
}
