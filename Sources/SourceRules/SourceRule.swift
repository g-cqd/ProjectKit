public import Foundation
internal import ProjectCore
public import RatchetCore

/// Declarative source-code rule executed by `SourceRuleEngine` (replaces `no-gcd.sh`, `check-tags.sh`,
/// `ci-gates.sh` trap/RFC checks, and duplicated per-repo grep gates).
public struct SourceRule: Codable, Sendable, Equatable {
    public enum Mode: String, Codable, Sendable {
        /// Every matching line is a violation (unless exempted by `allowMarker`).
        case forbid
        /// Every scanned file must match `pattern` at least once (e.g. `*Parser.swift` citing an RFC/§).
        case requirePerFile = "require-per-file"
        /// Every scanned file must have at most `maxLines` lines.
        case maxLines = "max-lines"
    }

    public var id: String
    public var mode: Mode
    /// Extended regex pattern (for `.forbid` and `.requirePerFile`).
    public var pattern: String?
    /// Line limit (for `.maxLines`).
    public var maxLines: Int?
    /// Globs of files to scan (default: `["Sources/**"]`).
    public var include: [String]
    /// Globs of files to skip (default: `["**/Fixtures/**", "**/Generated/**"]`).
    public var exclude: [String]
    /// Strip comments & string literals before matching (preserves line numbers).
    public var stripComments: Bool
    /// Optional per-line opt-out marker in the raw source line (e.g. `"// lint:allow"`).
    public var allowMarker: String?
    public var message: String
    public var severity: ProjectDiagnostic.Severity

    public init(
        id: String,
        mode: Mode = .forbid,
        pattern: String? = nil,
        maxLines: Int? = nil,
        include: [String] = ["Sources/**"],
        exclude: [String] = ["**/Fixtures/**", "**/Generated/**"],
        stripComments: Bool = true,
        allowMarker: String? = "// lint:allow",
        message: String,
        severity: ProjectDiagnostic.Severity = .error
    ) {
        self.id = id
        self.mode = mode
        self.pattern = pattern
        self.maxLines = maxLines
        self.include = include
        self.exclude = exclude
        self.stripComments = stripComments
        self.allowMarker = allowMarker
        self.message = message
        self.severity = severity
    }

    /// Built-in family presets replacing scattered `.sh` and `.swiftlint.yml` custom rules.
    public enum Preset: String, Codable, Sendable, CaseIterable {
        case noGCD = "no-gcd"
        case noTraps = "no-traps"
        case noSwiftRegex = "no-swift-regex"
        case noStrtod = "no-strtod"
        case noWorkMarkers = "no-work-markers"
        case noAsAny = "no-as-any"
        case noUnsafelyUnwrapped = "no-unsafely-unwrapped"

        public func rule(
            include: [String] = ["Sources/**"],
            exclude: [String] = ["**/Fixtures/**", "**/Generated/**"]
        ) -> SourceRule {
            let (pattern, stripComments, allowMarker, message): (String, Bool, String?, String) =
                switch self {
                    case .noGCD:
                        (
                            #"\bimport\s+Dispatch\b|\bDispatchQueue\b|\bDispatchSource\b|\bDispatchSemaphore\b|\bDispatchGroup\b|\bDispatchWorkItem\b|\bdispatch_(async|sync)\b"#,
                            true, "// lint:allow",
                            "GCD is prohibited in implementation code — use Swift concurrency instead"
                        )
                    case .noTraps:
                        (
                            #"\b(fatalError|preconditionFailure|assertionFailure|precondition|assert)\s*\(|\.unsafelyUnwrapped\b"#,
                            true, "// lint:allow",
                            "process-aborting trap forbidden in checked target — return a typed error instead"
                        )
                    case .noSwiftRegex:
                        (
                            #"\bRegex\s*[\(<]|\bimport\s+_StringProcessing\b"#,
                            true, "// lint:allow",
                            "uses Swift Regex instead of AemiRegex"
                        )
                    case .noStrtod:
                        (
                            #"\bstrtod\s*\("#,
                            true, "// lint:allow",
                            "strtod() is locale-sensitive; use a locale-independent decimal parser"
                        )
                    case .noWorkMarkers:
                        (
                            #"\b("# + "TO" + "DO|" + "FIX" + #"ME)\b"#,
                            false, nil,
                            "work marker forbidden in sources; track work in the roadmap or an issue"
                        )
                    case .noAsAny:
                        (
                            #"\bas\s+Any\b"#,
                            true, "// lint:allow",
                            "avoid `as Any` — erasing to Any defeats the type system"
                        )
                    case .noUnsafelyUnwrapped:
                        (
                            #"\.unsafelyUnwrapped\b"#,
                            true, "// lint:allow",
                            "`.unsafelyUnwrapped` traps on nil in release — unwrap safely"
                        )
                }
            return SourceRule(
                id: rawValue,
                mode: .forbid,
                pattern: pattern,
                include: include,
                exclude: exclude,
                stripComments: stripComments,
                allowMarker: allowMarker,
                message: message
            )
        }
    }
}

/// Evaluates `SourceRule` sets deterministically across a directory tree or explicit file list.
public enum SourceRuleEngine {
    /// Evaluates `rules` over matching `.swift` files under `root` (or `explicitFiles` relative to `root`).
    public static func evaluate(
        rules: [SourceRule],
        in root: URL,
        explicitFiles: [String]? = nil
    ) -> [ProjectDiagnostic] {
        var diagnostics: [ProjectDiagnostic] = []
        var fileCache: [String: (raw: String, stripped: String)] = [:]

        func content(of rel: String) -> (raw: String, stripped: String)? {
            if let cached = fileCache[rel] { return cached }
            guard let raw = try? String(contentsOf: root.appending(path: rel), encoding: .utf8) else { return nil }
            let pair = (raw, SwiftLexing.strippingCommentsAndStrings(raw))
            fileCache[rel] = pair
            return pair
        }

        for rule in rules {
            let candidates: [String]
            if let explicitFiles {
                candidates =
                    explicitFiles.filter { rel in
                        (rule.include.isEmpty || GlobMatcher.matchesAny(rel, patterns: rule.include))
                            && (rule.exclude.isEmpty || !GlobMatcher.matchesAny(rel, patterns: rule.exclude))
                    }
                    .sorted()
            } else {
                candidates = SourceWalker.files(
                    in: root,
                    include: rule.include,
                    exclude: rule.exclude,
                    extensions: ["swift"]
                )
            }

            let regex = rule.pattern.flatMap { try? NSRegularExpression(pattern: $0) }
            for rel in candidates {
                guard let pair = content(of: rel) else { continue }
                let rawLines = pair.raw.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                let scanText = rule.stripComments ? pair.stripped : pair.raw
                let scanLines = scanText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

                switch rule.mode {
                    case .maxLines:
                        if let limit = rule.maxLines, rawLines.count > limit {
                            diagnostics.append(
                                ProjectDiagnostic(
                                    ruleID: rule.id,
                                    severity: rule.severity,
                                    path: rel,
                                    line: limit + 1,
                                    message: "\(rule.message) (\(rawLines.count) lines > \(limit))"
                                )
                            )
                        }
                    case .requirePerFile:
                        guard let regex else { continue }
                        let range = NSRange(scanText.startIndex ..< scanText.endIndex, in: scanText)
                        if regex.firstMatch(in: scanText, range: range) == nil {
                            diagnostics.append(
                                ProjectDiagnostic(
                                    ruleID: rule.id,
                                    severity: rule.severity,
                                    path: rel,
                                    line: 1,
                                    message: rule.message
                                )
                            )
                        }
                    case .forbid:
                        guard let regex else { continue }
                        for (idx, line) in scanLines.enumerated() {
                            if let allow = rule.allowMarker, idx < rawLines.count, rawLines[idx].contains(allow) {
                                continue
                            }
                            let range = NSRange(line.startIndex ..< line.endIndex, in: line)
                            if regex.firstMatch(in: line, range: range) != nil {
                                diagnostics.append(
                                    ProjectDiagnostic(
                                        ruleID: rule.id,
                                        severity: rule.severity,
                                        path: rel,
                                        line: idx + 1,
                                        message: rule.message
                                    )
                                )
                            }
                        }
                }
            }
        }
        return diagnostics.sorted { ($0.path, $0.line ?? 0, $0.ruleID) < ($1.path, $1.line ?? 0, $1.ruleID) }
    }

    /// Projects `.forbid` regex rules into a SwiftLint `custom_rules:` YAML block so editors show live diagnostics.
    public static func renderSwiftLintCustomRulesYAML(_ rules: [SourceRule]) -> String {
        let forbidRules = rules.filter { $0.mode == .forbid && $0.pattern != nil }
        guard !forbidRules.isEmpty else { return "" }
        var lines = ["custom_rules:"]
        for rule in forbidRules {
            let key = rule.id.replacingOccurrences(of: "-", with: "_")
            let escapedPattern = (rule.pattern ?? "").replacingOccurrences(of: "'", with: "''")
            let escapedMsg = rule.message.replacingOccurrences(of: "\"", with: "\\\"")
            lines.append("  \(key):")
            lines.append("    name: \"\(rule.id)\"")
            lines.append("    regex: '\(escapedPattern)'")
            lines.append("    message: \"\(escapedMsg)\"")
            lines.append("    severity: \(rule.severity == .warning ? "warning" : "error")")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
