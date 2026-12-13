internal import Foundation

/// Lightweight, iterative Swift source lexer for comment/string stripping and `import` discovery.
/// Preserves exact newline counts so line numbers map 1:1 to the original file.
public enum SwiftLexing {
    /// Returns a copy of `source` with line comments (`//…`), nested block comments (`/*…*/`),
    /// and string literals replaced by spaces while preserving every `\n`.
    public static func strippingCommentsAndStrings(_ source: String) -> String {
        let bytes = Array(source.utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        let n = bytes.count
        var i = 0
        var blockDepth = 0
        var inLineComment = false
        var inString = false
        var stringHashes = 0
        var isMultilineString = false

        while i < n {
            let b = bytes[i]
            if inLineComment {
                if b == 0x0A {
                    inLineComment = false
                    out.append(0x0A)
                } else {
                    out.append(0x20)
                }
                i += 1
                continue
            }
            if blockDepth > 0 {
                if b == 0x2F, i + 1 < n, bytes[i + 1] == 0x2A {
                    blockDepth += 1
                    out.append(0x20)
                    out.append(0x20)
                    i += 2
                } else if b == 0x2A, i + 1 < n, bytes[i + 1] == 0x2F {
                    blockDepth -= 1
                    out.append(0x20)
                    out.append(0x20)
                    i += 2
                } else {
                    out.append(b == 0x0A ? 0x0A : 0x20)
                    i += 1
                }
                continue
            }
            if inString {
                if b == 0x5C, !isMultilineString || stringHashes == 0 {
                    // Backslash escape: skip next byte if present (unless newline)
                    out.append(0x20)
                    i += 1
                    if i < n {
                        out.append(bytes[i] == 0x0A ? 0x0A : 0x20)
                        i += 1
                    }
                    continue
                }
                if isMultilineString {
                    if b == 0x22, i + 2 < n, bytes[i + 1] == 0x22, bytes[i + 2] == 0x22,
                        hasHashes(bytes, at: i + 3, count: stringHashes)
                    {
                        let total = 3 + stringHashes
                        for _ in 0 ..< total { out.append(0x20) }
                        i += total
                        inString = false
                        continue
                    }
                } else if b == 0x22, hasHashes(bytes, at: i + 1, count: stringHashes) {
                    let total = 1 + stringHashes
                    for _ in 0 ..< total { out.append(0x20) }
                    i += total
                    inString = false
                    continue
                }
                out.append(b == 0x0A ? 0x0A : 0x20)
                i += 1
                continue
            }

            // Normal code mode
            if b == 0x2F, i + 1 < n, bytes[i + 1] == 0x2F {
                inLineComment = true
                out.append(0x20)
                out.append(0x20)
                i += 2
                continue
            }
            if b == 0x2F, i + 1 < n, bytes[i + 1] == 0x2A {
                blockDepth = 1
                out.append(0x20)
                out.append(0x20)
                i += 2
                continue
            }
            // Raw string prefix `#"..."#` or `###"""..."""###`
            if b == 0x23 {
                var h = 0
                while i + h < n, bytes[i + h] == 0x23 { h += 1 }
                if i + h < n, bytes[i + h] == 0x22 {
                    let multi = (i + h + 2 < n && bytes[i + h + 1] == 0x22 && bytes[i + h + 2] == 0x22)
                    let openLen = h + (multi ? 3 : 1)
                    for _ in 0 ..< openLen { out.append(0x20) }
                    i += openLen
                    inString = true
                    stringHashes = h
                    isMultilineString = multi
                    continue
                }
            }
            if b == 0x22 {
                let multi = (i + 2 < n && bytes[i + 1] == 0x22 && bytes[i + 2] == 0x22)
                let openLen = multi ? 3 : 1
                for _ in 0 ..< openLen { out.append(0x20) }
                i += openLen
                inString = true
                stringHashes = 0
                isMultilineString = multi
                continue
            }
            out.append(b)
            i += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Extracted module import statement.
    public struct ImportedModule: Sendable, Equatable, Hashable {
        public var name: String
        public var line: Int
        public var isTestable: Bool
        public var isExported: Bool

        public init(name: String, line: Int, isTestable: Bool = false, isExported: Bool = false) {
            self.name = name
            self.line = line
            self.isTestable = isTestable
            self.isExported = isExported
        }
    }

    private static let importModifiers: Set<String> = [
        "public", "package", "internal", "fileprivate", "private", "open",
        "@_exported", "@testable", "@preconcurrency", "@_implementationOnly", "@_spi"
    ]
    private static let importKinds: Set<String> = [
        "typealias", "struct", "class", "enum", "protocol", "let", "var", "func"
    ]

    /// Extracts all top-level/conditional Swift `import` module names from `source`, ignoring comments and strings.
    public static func importedModules(in source: String) -> [ImportedModule] {
        let clean = strippingCommentsAndStrings(source)
        var imports: [ImportedModule] = []
        let lines = clean.split(separator: "\n", omittingEmptySubsequences: false)
        for (idx, rawLine) in lines.enumerated() {
            // Strip `@_spi(...)` attribute arguments before splitting whitespace
            let trimmed = stripAttributeArgs(String(rawLine)).trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let tokens = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == ";" }).map(String.init)
            guard let importIndex = tokens.firstIndex(of: "import") else { continue }
            let prefix = tokens[..<importIndex]
            guard prefix.allSatisfy({ importModifiers.contains($0) }) else { continue }
            var nextIdx = importIndex + 1
            if nextIdx < tokens.count && importKinds.contains(tokens[nextIdx]) {
                nextIdx += 1
            }
            guard nextIdx < tokens.count else { continue }
            let rawTarget = tokens[nextIdx]
            let moduleName = String(rawTarget.prefix(while: { $0.isLetter || $0.isNumber || $0 == "_" }))
            guard !moduleName.isEmpty else { continue }
            imports.append(
                ImportedModule(
                    name: moduleName,
                    line: idx + 1,
                    isTestable: prefix.contains("@testable"),
                    isExported: prefix.contains("@_exported")
                )
            )
        }
        return imports
    }

    private static func hasHashes(_ bytes: [UInt8], at index: Int, count: Int) -> Bool {
        guard count > 0 else { return true }
        guard index + count <= bytes.count else { return false }
        for offset in 0 ..< count where bytes[index + offset] != 0x23 { return false }
        return true
    }

    private static func stripAttributeArgs(_ line: String) -> String {
        var result = ""
        var depth = 0
        for ch in line {
            if ch == "(" {
                depth += 1
            } else if ch == ")" && depth > 0 {
                depth -= 1
            } else if depth == 0 {
                result.append(ch)
            }
        }
        return result
    }
}
