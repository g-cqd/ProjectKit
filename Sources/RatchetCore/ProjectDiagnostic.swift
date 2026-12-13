/// Canonical diagnostic emitted by any `ProjectKit` rule, graph check, or ratchet.
public struct ProjectDiagnostic: Codable, Sendable, Equatable, Hashable, CustomStringConvertible {
    public enum Severity: String, Codable, Sendable, Hashable {
        case error
        case warning
        case note
    }

    public var ruleID: String
    public var severity: Severity
    public var path: String
    public var line: Int?
    public var message: String

    public init(
        ruleID: String,
        severity: Severity = .error,
        path: String,
        line: Int? = nil,
        message: String
    ) {
        self.ruleID = ruleID
        self.severity = severity
        self.path = path
        self.line = line
        self.message = message
    }

    public var description: String {
        if let line {
            return "\(path):\(line): \(severity.rawValue): [\(ruleID)] \(message)"
        }
        return "\(path): \(severity.rawValue): [\(ruleID)] \(message)"
    }

    /// Formats as a GitHub Actions workflow command (`::error file=...,line=...::...`).
    public var gitHubAnnotation: String {
        let level = severity == .note ? "notice" : severity.rawValue
        let loc = line.map { "file=\(path),line=\($0)" } ?? "file=\(path)"
        return "::\(level) \(loc)::[\(ruleID)] \(message)"
    }
}
