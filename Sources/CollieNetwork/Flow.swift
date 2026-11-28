import Foundation

public struct Header: Codable, Equatable, Sendable {
    public var name: String
    public var value: String
    public init(name: String, value: String) { self.name = name; self.value = value }
}

/// Raw bytes as sent on the wire (still content-encoded); `data` holds at most the addon's body cap.
public struct Body: Codable, Equatable, Sendable {
    public var size: Int
    public var truncated: Bool
    public var contentEncoding: String?
    public var data: Data
    public init(size: Int, truncated: Bool = false, contentEncoding: String? = nil, data: Data) {
        self.size = size; self.truncated = truncated; self.contentEncoding = contentEncoding; self.data = data
    }
}

public struct FlowTiming: Codable, Equatable, Sendable {
    public var start: Date
    public var ttfb: Date?
    public var end: Date?
}

public struct FlowTLS: Codable, Equatable, Sendable {
    public var sni: String?
    public var alpn: String?
    public init(sni: String?, alpn: String?) { self.sni = sni; self.alpn = alpn }
}

public enum FlowState: Codable, Equatable, Sendable {
    case pending, done, failed(String), tunneled
}

public struct Flow: Codable, Equatable, Sendable {
    public var id: String
    /// The emulator's serial (kept, written and read, for emulators only); `target` is the session's `NetTarget.id`.
    public var serial: String?
    /// Absent in a flow from before targets: decoding reads `serial` as the target.
    public var target: String? = nil
    public var started: Date
    public var method: String
    public var url: String
    public var httpVersion: String
    public var reqHeaders: [Header]
    public var reqBody: Body?
    public var status: Int?
    public var reason: String?
    public var resHeaders: [Header]
    public var resBody: Body?
    public var timing: FlowTiming
    public var state: FlowState
    public var tls: FlowTLS?
    public var mappedBy: String?

    enum CodingKeys: String, CodingKey {
        case id, serial, target, started, method, url, httpVersion, reqHeaders, reqBody, status, reason, resHeaders, resBody
        case timing, state, tls, mappedBy
    }

    public var summary: FlowSummary {
        let u = URLComponents(string: url)
        var path = u?.percentEncodedPath ?? url
        if path.isEmpty { path = "/" }
        if let q = u?.percentEncodedQuery { path += "?" + q }
        return FlowSummary(
            id: id, method: method, host: u?.host ?? "", path: path, status: status, size: resBody?.size,
            durationMs: timing.end.map { Int(($0.timeIntervalSince(timing.start) * 1000).rounded()) }, state: state,
            mappedBy: mappedBy, target: target ?? serial)
    }
}

extension Flow {
    /// As synthesized, plus `target ?? serial`: an old flow (only `serial`) reads as targeted at its emulator.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        serial = try c.decodeIfPresent(String.self, forKey: .serial)
        target = try c.decodeIfPresent(String.self, forKey: .target) ?? serial
        started = try c.decode(Date.self, forKey: .started)
        method = try c.decode(String.self, forKey: .method)
        url = try c.decode(String.self, forKey: .url)
        httpVersion = try c.decode(String.self, forKey: .httpVersion)
        reqHeaders = try c.decode([Header].self, forKey: .reqHeaders)
        reqBody = try c.decodeIfPresent(Body.self, forKey: .reqBody)
        status = try c.decodeIfPresent(Int.self, forKey: .status)
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
        resHeaders = try c.decode([Header].self, forKey: .resHeaders)
        resBody = try c.decodeIfPresent(Body.self, forKey: .resBody)
        timing = try c.decode(FlowTiming.self, forKey: .timing)
        state = try c.decode(FlowState.self, forKey: .state)
        tls = try c.decodeIfPresent(FlowTLS.self, forKey: .tls)
        mappedBy = try c.decodeIfPresent(String.self, forKey: .mappedBy)
    }
}

public struct FlowSummary: Codable, Equatable, Sendable {
    public var id: String
    public var method: String
    public var host: String
    public var path: String
    public var status: Int?
    public var size: Int?
    public var durationMs: Int?
    public var state: FlowState
    /// The map rule that answered or cut it (`Flow.mappedBy`), not the server.
    public var mappedBy: String?
    /// The session's `NetTarget.id` (nil in a summary from before targets).
    public var target: String? = nil
    public var mapped: Bool { mappedBy != nil }
}
