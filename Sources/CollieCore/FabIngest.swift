import Foundation

public enum FabStatusEvent: String, Codable, Sendable, Equatable, CaseIterable {
    case started, inProgress, needsHuman, failed, done
}

public enum FabCloseResult: String, Codable, Sendable, Equatable, CaseIterable {
    case done, failed, deferred
}
