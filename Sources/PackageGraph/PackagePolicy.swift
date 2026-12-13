public import Foundation
internal import ProjectCore
public import RatchetCore

/// Declarative manifest, layering, dependency-pinning, and import-audit checks over a Swift package.
public enum PackagePolicy {
    /// Target-to-allowed-internal-targets DAG check (replaces `check-layers.py`).
    public struct Layering: Codable, Sendable, Equatable {
        /// Allowed internal target dependencies per library target. Any unlisted library target is flagged.
        public var allowed: [String: [String]]
        /// Forbid any target (including tests) from depending on an executable target.
        public var forbidExecutableDependencies: Bool

        public init(allowed: [String: [String]], forbidExecutableDependencies: Bool = true) {
            self.allowed = allowed
            self.forbidExecutableDependencies = forbidExecutableDependencies
        }

        private static func diagnostic(_ message: String) -> ProjectDiagnostic {
            ProjectDiagnostic(ruleID: "package-layers", path: "Package.swift", message: message)
        }

        public func evaluate(against dump: PackageDump) -> [ProjectDiagnostic] {
            var diagnostics: [ProjectDiagnostic] = []
            let targetNames = Set(dump.targets.map(\.name))
            let executables = Set(dump.targets.filter { $0.type == "executable" }.map(\.name))

            for target in dump.targets.sorted(by: { $0.name < $1.name }) {
                let internalDeps = Set(
                    target.dependencies.filter { !$0.isProduct && targetNames.contains($0.name) }.map(\.name)
                )
                if forbidExecutableDependencies {
                    for exec in internalDeps.intersection(executables).sorted() {
                        diagnostics.append(Self.diagnostic("target '\(target.name)' depends on executable '\(exec)'"))
                    }
                }
                guard target.type == "regular" else { continue }
                guard let permitted = allowed[target.name] else {
                    diagnostics.append(
                        Self.diagnostic("library target '\(target.name)' is not listed in layering policy")
                    )
                    continue
                }
                let allowedSet = Set(permitted)
                for forbidden in internalDeps.subtracting(allowedSet).sorted() {
                    diagnostics.append(
                        Self.diagnostic("target '\(target.name)' depends on '\(forbidden)', which layering forbids")
                    )
                }
            }
            return diagnostics
        }
    }

    /// Dependency pinning & canonical-URL contract (replaces `dependency-pinning.py` and `family-pins.sh`).
    public struct PinPolicy: Codable, Sendable, Equatable {
        /// Forbid any remote dependency pinned to a moving branch (`branch:`).
        public var forbidBranches: Bool
        /// Forbid local filesystem path dependencies (`path:`).
        public var forbidLocalPaths: Bool
        /// Require revision pins to be full 40-char lowercase hexadecimal SHAs.
        public var requireFullHexRevision: Bool
        /// Map from lowercase package identity -> required canonical remote URL.
        public var canonicalURLs: [String: String]

        public init(
            forbidBranches: Bool = true,
            forbidLocalPaths: Bool = false,
            requireFullHexRevision: Bool = true,
            canonicalURLs: [String: String] = [:]
        ) {
            self.forbidBranches = forbidBranches
            self.forbidLocalPaths = forbidLocalPaths
            self.requireFullHexRevision = requireFullHexRevision
            self.canonicalURLs = canonicalURLs
        }

        public func evaluate(against dump: PackageDump) -> [ProjectDiagnostic] {
            var diagnostics: [ProjectDiagnostic] = []
            for dep in dump.dependencies.sorted(by: { $0.identity < $1.identity }) {
                if forbidLocalPaths && dep.isLocal {
                    diagnostics.append(
                        ProjectDiagnostic(
                            ruleID: "package-pins",
                            path: "Package.swift",
                            message: "dependency '\(dep.identity)' uses a local filesystem path"
                        )
                    )
                }
                if forbidBranches && dep.requirementKind == .branch {
                    diagnostics.append(
                        ProjectDiagnostic(
                            ruleID: "package-pins",
                            path: "Package.swift",
                            message:
                                "dependency '\(dep.identity)' pins a moving branch ('\(dep.requirementValue ?? "")'); use SemVer or a 40-hex revision"
                        )
                    )
                }
                if requireFullHexRevision && dep.requirementKind == .revision {
                    let rev = dep.requirementValue ?? ""
                    let isHex40 =
                        rev.count == 40 && rev.allSatisfy { ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") }
                    if !isHex40 {
                        diagnostics.append(
                            ProjectDiagnostic(
                                ruleID: "package-pins",
                                path: "Package.swift",
                                message:
                                    "dependency '\(dep.identity)' revision '\(rev)' must be a full lowercase 40-hex SHA"
                            )
                        )
                    }
                }
                if let expectedURL = canonicalURLs[dep.identity.lowercased()], dep.location != expectedURL {
                    diagnostics.append(
                        ProjectDiagnostic(
                            ruleID: "package-pins",
                            path: "Package.swift",
                            message:
                                "dependency '\(dep.identity)' uses '\(dep.location ?? "<none>")', expected canonical '\(expectedURL)'"
                        )
                    )
                }
            }
            return diagnostics
        }
    }

    /// Checks `Package.swift` source text for required canonical SwiftSettings (replaces `check-manifest-settings.sh`).
    public static func evaluateRequiredSettings(
        manifestText: String,
        required: [String],
        requireAnyOf: [[String]] = []
    ) -> [ProjectDiagnostic] {
        var diagnostics: [ProjectDiagnostic] = []
        for token in required where !manifestText.contains(token) {
            diagnostics.append(
                ProjectDiagnostic(
                    ruleID: "manifest-settings",
                    path: "Package.swift",
                    message: "missing canonical setting '\(token)'"
                )
            )
        }
        for group in requireAnyOf where !group.isEmpty && !group.contains(where: { manifestText.contains($0) }) {
            diagnostics.append(
                ProjectDiagnostic(
                    ruleID: "manifest-settings",
                    path: "Package.swift",
                    message: "missing one of required settings: \(group.joined(separator: " | "))"
                )
            )
        }
        return diagnostics
    }

    /// Checks a flattened dependency list (from `swift package show-dependencies --format flatlist`)
    /// or `PackageDump.dependencies` against forbidden package/URL substrings (for example `"swift-nio"`).
    public static func evaluateForbiddenDependencies(
        flatDependencyOutput: String,
        forbidden: [String]
    ) -> [ProjectDiagnostic] {
        var diagnostics: [ProjectDiagnostic] = []
        let lowered = flatDependencyOutput.lowercased()
        for banned in forbidden where lowered.contains(banned.lowercased()) {
            diagnostics.append(
                ProjectDiagnostic(
                    ruleID: "forbidden-dependency",
                    path: "Package.swift",
                    message: "dependency graph contains forbidden package '\(banned)'"
                )
            )
        }
        return diagnostics
    }

    /// Common Apple/Linux/Swift system modules that never require an explicit `Package.swift` target dependency.
    public static let standardSystemModules: Set<String> = Set(
        ("Swift Foundation FoundationEssentials FoundationNetworking FoundationXML "
            + "Darwin Glibc Musl ucrt WinSDK CDispatch Dispatch "
            + "Synchronization Testing XCTest PackageDescription PackagePlugin "
            + "os OSLog CoreFoundation CoreGraphics CoreImage CoreText CoreVideo "
            + "CoreMedia CoreAudio CoreServices CoreWLAN CoreLocation CoreML "
            + "AppKit UIKit SwiftUI Combine CryptoKit Security Network "
            + "Metal MetalKit QuartzCore AVFoundation ImageIO PDFKit WebKit "
            + "UniformTypeIdentifiers Vision NaturalLanguage Accelerate simd "
            + "Compression zlib SQLite3 IOKit SystemConfiguration Virtualization "
            + "ServiceManagement UserNotifications AuthenticationServices LocalAuthentication "
            + "DeviceCheck StoreKit CloudKit MetricKit Observation SwiftData "
            + "FoundationModels System MachO ObjectiveC Cxx CxxStdlib "
            + "_StringProcessing _Concurrency _Differentiation")
            .split(separator: " ").map(String.init)
    )

    /// Pure-Swift import audit: verifies every `import <Module>` in every target's Swift files is
    /// either declared in that target's `Package.swift` dependencies, a system module, or in `whitelist`.
    /// Replaces `Scripts/dependency-audit.sh` with zero external binaries on both macOS and Linux.
    public static func auditDeclaredImports(
        in root: URL,
        dump: PackageDump,
        whitelist: Set<String> = []
    ) -> [ProjectDiagnostic] {
        var diagnostics: [ProjectDiagnostic] = []
        let system = standardSystemModules.union(whitelist)
        let knownTargets = Set(dump.targets.map(\.name))

        for target in dump.targets.sorted(by: { $0.name < $1.name }) {
            let dir = root.appending(path: target.resolvedDirectory)
            guard FileManager.default.fileExists(atPath: dir.path) else { continue }
            var declared = Set(target.dependencies.map(\.name))
            declared.insert(target.name)

            let swiftFiles = SourceWalker.files(
                in: dir,
                exclude: ["**/Fixtures/**", "**/Resources/**"],
                extensions: ["swift"]
            )
            for relInTarget in swiftFiles {
                let fullRel = "\(target.resolvedDirectory)/\(relInTarget)"
                guard let text = try? String(contentsOf: dir.appending(path: relInTarget), encoding: .utf8) else {
                    continue
                }
                for imp in SwiftLexing.importedModules(in: text) {
                    if system.contains(imp.name) || declared.contains(imp.name) { continue }
                    // Flag undeclared internal target imports unconditionally; also flag external undeclared imports
                    // unless the target declares a product whose package matches (conservative against false positives
                    // for re-exported C shims when the package itself is declared).
                    let isInternal = knownTargets.contains(imp.name)
                    if isInternal
                        || !target.dependencies.contains(where: { $0.package?.lowercased() == imp.name.lowercased() })
                    {
                        diagnostics.append(
                            ProjectDiagnostic(
                                ruleID: "declared-imports",
                                path: fullRel,
                                line: imp.line,
                                message:
                                    "target '\(target.name)' imports '\(imp.name)' without declaring it in Package.swift"
                            )
                        )
                    }
                }
            }
        }
        return diagnostics
    }
}
