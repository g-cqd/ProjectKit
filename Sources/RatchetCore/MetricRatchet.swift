public import Foundation
internal import ProjectCore

/// Generic monotonic metric ratchet (values may fall freely, never rise above budget) plus exact-match
/// suppression ratchets and SE-0458 strict-memory-safety census.
public enum MetricRatchet {
    /// One row of a committed TSV ratchet budget (`key\tmaxValue` or `key\tmaxUnsafe\texactSuppressions`).
    public struct BudgetRow: Codable, Sendable, Equatable {
        public var key: String
        public var maxValue: Int
        public var exactSecondary: Int?

        public init(key: String, maxValue: Int, exactSecondary: Int? = nil) {
            self.key = key
            self.maxValue = maxValue
            self.exactSecondary = exactSecondary
        }
    }

    /// Parses a TSV budget file (ignoring `#` comments and header rows whose second column is non-numeric).
    public static func parseTSV(_ text: String) -> [BudgetRow] {
        var rows: [BudgetRow] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let cols = line.split(separator: "\t").map(String.init)
            guard cols.count >= 2, let first = Int(cols[1]) else { continue }
            let second = cols.count >= 3 ? Int(cols[2]) : nil
            rows.append(BudgetRow(key: cols[0], maxValue: first, exactSecondary: second))
        }
        return rows
    }

    /// Compares measured `(key -> (primary, secondary?))` counts against `budget`:
    /// - `primary` may fall freely, must never exceed `row.maxValue` (or `0` for unlisted keys when `forbidUnknownKeys`).
    /// - `secondary` (when present) must match `row.exactSecondary` exactly so suppressions cannot silently shift.
    public static func evaluate(
        measured: [String: (primary: Int, secondary: Int?)],
        budget: [BudgetRow],
        ruleID: String = "ratchet",
        budgetPath: String = ".ci/ratchet.tsv",
        forbidUnknownKeys: Bool = true
    ) -> [ProjectDiagnostic] {
        var diagnostics: [ProjectDiagnostic] = []
        let byKey = Dictionary(uniqueKeysWithValues: budget.map { ($0.key, $0) })

        for (key, value) in measured.sorted(by: { $0.key < $1.key }) {
            guard let row = byKey[key] else {
                if forbidUnknownKeys && (value.primary > 0 || (value.secondary ?? 0) > 0) {
                    diagnostics.append(
                        ProjectDiagnostic(
                            ruleID: ruleID,
                            path: budgetPath,
                            message: "\(key): measured \(value.primary) (unlisted in budget; ceiling is 0)"
                        )
                    )
                }
                continue
            }
            if value.primary > row.maxValue {
                diagnostics.append(
                    ProjectDiagnostic(
                        ruleID: ruleID,
                        path: budgetPath,
                        message: "\(key): measured \(value.primary) exceeds budget ceiling \(row.maxValue)"
                    )
                )
            }
            if let expectedSec = row.exactSecondary {
                let actualSec = value.secondary ?? 0
                if actualSec != expectedSec {
                    diagnostics.append(
                        ProjectDiagnostic(
                            ruleID: ruleID,
                            path: budgetPath,
                            message: "\(key): suppression count \(actualSec) differs from exact budget \(expectedSec)"
                        )
                    )
                }
            }
        }
        return diagnostics
    }

    /// Suppression markers tracked by the SE-0458 strict-memory-safety census.
    public enum UnsafeSuppressionKind: String, Codable, Sendable, CaseIterable {
        case uncheckedSendable = "@unchecked Sendable"
        case nonisolatedUnsafe = "nonisolated(unsafe)"
        case unsafeAttribute = "@unsafe"
        case unsafeBitCast = "unsafeBitCast("
        case unsafeKeyword = "unsafe "
    }

    /// Scans Swift sources under `root` for unsafe suppression markers and checks that each has a
    /// `// SAFETY:` comment on the same line or within `safetyLookback` lines above it.
    public static func scanUnsafeSuppressions(
        in root: URL,
        include: [String] = ["Sources/**"],
        exclude: [String] = ["**/Fixtures/**", "**/Generated/**"],
        requireSafetyComment: Bool = true,
        safetyLookback: Int = 5
    ) -> (countsByFile: [String: Int], missingSafety: [ProjectDiagnostic]) {
        let files = SourceWalker.files(in: root, include: include, exclude: exclude, extensions: ["swift"])
        var counts: [String: Int] = [:]
        var missing: [ProjectDiagnostic] = []

        for rel in files {
            guard let raw = try? String(contentsOf: root.appending(path: rel), encoding: .utf8) else { continue }
            let rawLines = raw.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let strippedLines = SwiftLexing.strippingCommentsAndStrings(raw)
                .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            var fileCount = 0

            for (idx, line) in strippedLines.enumerated() {
                for kind in UnsafeSuppressionKind.allCases where line.contains(kind.rawValue) {
                    fileCount += 1
                    if requireSafetyComment {
                        let start = max(0, idx - safetyLookback)
                        let hasSafety = (start ... idx).contains { rawLines[$0].contains("SAFETY:") }
                        if !hasSafety {
                            missing.append(
                                ProjectDiagnostic(
                                    ruleID: "require-safety-comment",
                                    path: rel,
                                    line: idx + 1,
                                    message:
                                        "`\(kind.rawValue.trimmingCharacters(in: .whitespaces))` requires a `// SAFETY:` justification within \(safetyLookback) lines"
                                )
                            )
                        }
                    }
                }
            }
            if fileCount > 0 { counts[rel] = fileCount }
        }
        return (counts, missing)
    }
}
