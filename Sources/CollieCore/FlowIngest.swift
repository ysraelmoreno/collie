import Foundation

public enum FlowStatusEvent: String, Codable, Sendable, Equatable, CaseIterable {
    case started, inProgress, needsHuman, failed, done
}

public enum FlowCloseResult: String, Codable, Sendable, Equatable, CaseIterable {
    case done, failed, deferred
}
