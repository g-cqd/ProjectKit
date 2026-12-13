public import Foundation

/// Generalized documentation record numbering and ADR front-matter validator (`docs/adr`, `docs/roadmap`, `docs/diary`).
public enum RecordNumbering {
    /// A numbered documentation directory to check for unique leading numeric prefixes.
    public struct DirectoryRule: Codable, Sendable, Equatable {
        /// Repository-relative directory (for example `"docs/adr"`, `"docs/roadmap"`, `"docs/diary"`).
        public var directory: String
        /// Expected prefix style: `.fourDigit` (`NNNN-title.md`) or `.dateSequence` (`YYYY-MM-DD-NN.md`).
        public var style: PrefixStyle
        /// Whether to validate ADR front-matter (`status: accepted | superseded` and symmetric `supersedes`).
        public var checkADRFrontMatter: Bool

        public enum PrefixStyle: String, Codable, Sendable {
            case fourDigit = "four-digit"
            case dateSequence = "date-sequence"
        }

        public init(directory: String, style: PrefixStyle = .fourDigit, checkADRFrontMatter: Bool = false) {
            self.directory = directory
            self.style = style
            self.checkADRFrontMatter = checkADRFrontMatter
        }
    }

    /// Checks all configured directories under `root` for duplicate numbers, malformed names, and broken ADR links.
    public static func check(in root: URL, rules: [DirectoryRule]) -> [ProjectDiagnostic] {
        var diagnostics: [ProjectDiagnostic] = []
        for rule in rules {
            let dir = root.appending(path: rule.directory)
            let entries = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
                .filter { $0.hasSuffix(".md") && $0 != "README.md" && $0 != "INDEX.md" }
                .sorted()
            var seen: [String: String] = [:]
            var frontMatters: [String: [String: String]] = [:]

            for name in entries {
                let rel = "\(rule.directory)/\(name)"
                guard let key = extractKey(from: name, style: rule.style) else {
                    diagnostics.append(
                        ProjectDiagnostic(
                            ruleID: "record-numbering",
                            path: rel,
                            message: "filename does not match \(rule.style.rawValue) convention"
                        )
                    )
                    continue
                }
                if let prior = seen[key] {
                    diagnostics.append(
                        ProjectDiagnostic(
                            ruleID: "record-numbering",
                            path: rel,
                            message: "duplicate record number '\(key)' (already used by \(prior))"
                        )
                    )
                } else {
                    seen[key] = name
                }
                if rule.checkADRFrontMatter,
                    let text = try? String(contentsOf: dir.appending(path: name), encoding: .utf8)
                {
                    frontMatters[key] = parseFrontMatter(text)
                }
            }

            if rule.checkADRFrontMatter {
                diagnostics += checkADRLinks(directory: rule.directory, seen: seen, frontMatters: frontMatters)
            }
        }
        return diagnostics
    }

    /// Computes the next available 4-digit record number (`"0001"`, `"0002"`, ...) in `directory`.
    public static func nextFourDigitNumber(in root: URL, directory: String) -> String {
        let dir = root.appending(path: directory)
        let entries = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasSuffix(".md") }
        let highest = entries.compactMap { extractKey(from: $0, style: .fourDigit).flatMap(Int.init) }.max() ?? 0
        let next = String(highest + 1)
        return next.count < 4 ? String(repeating: "0", count: 4 - next.count) + next : next
    }

    private static func extractKey(from filename: String, style: DirectoryRule.PrefixStyle) -> String? {
        switch style {
            case .fourDigit:
                let prefix = filename.prefix(5)
                guard prefix.count == 5, prefix.last == "-", prefix.dropLast().allSatisfy(\.isNumber) else {
                    return nil
                }
                return String(prefix.dropLast())
            case .dateSequence:
                // Matches YYYY-MM-DD-NN (13 chars before '-' or '.')
                let stem = filename.hasSuffix(".md") ? String(filename.dropLast(3)) : filename
                let parts = stem.split(separator: "-")
                guard parts.count >= 4,
                    parts[0].count == 4, parts[0].allSatisfy(\.isNumber),
                    parts[1].count == 2, parts[1].allSatisfy(\.isNumber),
                    parts[2].count == 2, parts[2].allSatisfy(\.isNumber),
                    parts[3].count == 2, parts[3].allSatisfy(\.isNumber)
                else { return nil }
                return "\(parts[0])-\(parts[1])-\(parts[2])-\(parts[3])"
        }
    }

    private static func parseFrontMatter(_ text: String) -> [String: String] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return [:] }
        var fields: [String: String] = [:]
        for line in lines.dropFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "---" { break }
            guard let colon = trimmed.firstIndex(of: ":") else { continue }
            let key = String(trimmed[..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            fields[key] = value
        }
        return fields
    }

    private static func checkADRLinks(
        directory: String,
        seen: [String: String],
        frontMatters: [String: [String: String]]
    ) -> [ProjectDiagnostic] {
        var diagnostics: [ProjectDiagnostic] = []
        for (number, filename) in seen.sorted(by: { $0.key < $1.key }) {
            let rel = "\(directory)/\(filename)"
            let fields = frontMatters[number] ?? [:]
            switch fields["status"] {
                case "accepted":
                    continue
                case "superseded":
                    guard let successor = fields["superseded-by"] else {
                        diagnostics.append(
                            ProjectDiagnostic(
                                ruleID: "adr-front-matter",
                                path: rel,
                                message: "superseded, but missing `superseded-by:`"
                            )
                        )
                        continue
                    }
                    let succNum = String(successor.drop(while: { !$0.isNumber }).prefix(4))
                    guard let succFields = frontMatters[succNum] else {
                        diagnostics.append(
                            ProjectDiagnostic(
                                ruleID: "adr-front-matter",
                                path: rel,
                                message: "superseded by \(successor), which does not exist"
                            )
                        )
                        continue
                    }
                    if !succFields["supersedes", default: ""].contains("ADR-\(number)") {
                        diagnostics.append(
                            ProjectDiagnostic(
                                ruleID: "adr-front-matter",
                                path: rel,
                                message:
                                    "superseded by \(successor), which does not cite ADR-\(number) in `supersedes:`"
                            )
                        )
                    }
                case let other?:
                    diagnostics.append(
                        ProjectDiagnostic(
                            ruleID: "adr-front-matter",
                            path: rel,
                            message: "unexpected ADR status '\(other)'"
                        )
                    )
                case nil:
                    diagnostics.append(
                        ProjectDiagnostic(
                            ruleID: "adr-front-matter",
                            path: rel,
                            message: "missing `status:` in front matter"
                        )
                    )
            }
        }
        return diagnostics
    }
}
