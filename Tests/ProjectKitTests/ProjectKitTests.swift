import Foundation
import ProjectKit
import Testing

@Suite("ProjectKit")
struct ProjectKitTests {
    @Test("GlobMatcher handles **, *, ?, and anchored root paths")
    func globMatching() {
        #expect(GlobMatcher.matches("Sources/Foo/Bar.swift", pattern: "Sources/**"))
        #expect(GlobMatcher.matches("Sources/Foo/Bar.swift", pattern: "**/Bar.swift"))
        #expect(GlobMatcher.matches("Package.swift", pattern: "/Package.swift"))
        #expect(!GlobMatcher.matches("Sub/Package.swift", pattern: "/Package.swift"))
        #expect(GlobMatcher.matches("Sources/A/TestParser.swift", pattern: "Sources/**/*Parser.swift"))
        #expect(!GlobMatcher.matches("Sources/A/Test.swift", pattern: "Sources/**/*Parser.swift"))
    }

    @Test("SwiftLexing strips comments and raw/multiline strings while preserving line numbers")
    func swiftLexing() {
        let src = #"""
            // import Dispatch
            /* DispatchQueue.main /* nested */ */
            let s = "DispatchQueue.global()"
            let raw = #"fatalError("no")"#
            public import Foundation
            @testable import MyCore
            @_spi(Internal) internal import MySPI
            """#
        let stripped = SwiftLexing.strippingCommentsAndStrings(src)
        #expect(!stripped.contains("Dispatch"))
        #expect(!stripped.contains("fatalError"))
        #expect(stripped.split(separator: "\n", omittingEmptySubsequences: false).count == 7)

        let imports = SwiftLexing.importedModules(in: src)
        #expect(imports.map(\.name) == ["Foundation", "MyCore", "MySPI"])
        #expect(imports[1].isTestable)
        #expect(imports[1].line == 6)
    }

    @Test("SourceRuleEngine detects GCD, traps, RFC citations, max-lines, and respects allowMarker")
    func sourceRuleEngine() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ProjectKitTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: dir.appending(path: "Sources/Net"),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: dir) }

        let badFile = """
            import Dispatch
            // fatalError("ignored in comment")
            func ok() { fatalError("allowed") } // lint:allow
            func bad() { precondition(false) }
            """
        try badFile.write(to: dir.appending(path: "Sources/Net/WireParser.swift"), atomically: true, encoding: .utf8)

        let rules: [SourceRule] = [
            SourceRule.Preset.noGCD.rule(),
            SourceRule.Preset.noTraps.rule(),
            SourceRule(
                id: "rfc-citation",
                mode: .requirePerFile,
                pattern: #"RFC\s*[0-9]|§"#,
                include: ["Sources/**/*Parser.swift"],
                stripComments: false,
                message: "wire parser must cite an RFC or §"
            ),
            SourceRule(
                id: "file-limit",
                mode: .maxLines,
                maxLines: 3,
                include: ["Sources/**"],
                message: "file exceeds line budget"
            )
        ]
        let diags = SourceRuleEngine.evaluate(rules: rules, in: dir)
        #expect(diags.map(\.ruleID) == ["no-gcd", "rfc-citation", "file-limit", "no-traps"])
        #expect(diags[0].line == 1)
        #expect(diags[3].line == 4)

        let yaml = SourceRuleEngine.renderSwiftLintCustomRulesYAML(rules)
        #expect(yaml.contains("no_gcd:"))
        #expect(yaml.contains("no_traps:"))
    }

    @Test("PackagePolicy enforces target layering, pin policy, manifest settings, and declared imports")
    func packagePolicy() throws {
        let dump = PackageDump(
            name: "Demo",
            dependencies: [
                .init(
                    identity: "aemi",
                    location: "https://github.com/g-cqd/Aemi.git",
                    requirementKind: .range,
                    requirementValue: "0.1.5"
                ),
                .init(
                    identity: "moving",
                    location: "https://github.com/example/moving.git",
                    requirementKind: .branch,
                    requirementValue: "main"
                ),
                .init(
                    identity: "shortrev",
                    location: "https://github.com/example/short.git",
                    requirementKind: .revision,
                    requirementValue: "deadbeef"
                )
            ],
            targets: [
                .init(name: "Core", type: "regular", dependencies: []),
                .init(name: "AppLib", type: "regular", dependencies: [.init(name: "Core"), .init(name: "CLI")]),
                .init(name: "CLI", type: "executable", dependencies: [.init(name: "AppLib")])
            ]
        )

        let layerPolicy = PackagePolicy.Layering(allowed: ["Core": [], "AppLib": ["Core"]])
        let layerDiags = layerPolicy.evaluate(against: dump)
        #expect(layerDiags.count == 2)
        #expect(layerDiags.contains { $0.message.contains("depends on executable 'CLI'") })

        let pinPolicy = PackagePolicy.PinPolicy(
            canonicalURLs: ["aemi": "https://github.com/g-cqd/Aemi.git"]
        )
        let pinDiags = pinPolicy.evaluate(against: dump)
        #expect(pinDiags.count == 2)
        #expect(pinDiags.contains { $0.message.contains("moving branch") })
        #expect(pinDiags.contains { $0.message.contains("40-hex") })

        let settingsDiags = PackagePolicy.evaluateRequiredSettings(
            manifestText: "swiftLanguageMode(.v6)",
            required: ["swiftLanguageMode(.v6)", #"enableUpcomingFeature("ExistentialAny")"#],
            requireAnyOf: [["treatAllWarnings(as: .error)", "-warnings-as-errors"]]
        )
        #expect(settingsDiags.count == 2)

        let forbiddenDiags = PackagePolicy.evaluateForbiddenDependencies(
            flatDependencyOutput: "swift-nio (2.70.0)",
            forbidden: ["swift-nio"]
        )
        #expect(forbiddenDiags.count == 1)

        // Declared-imports check over temp tree
        let dir = FileManager.default.temporaryDirectory.appending(path: "ProjectKitImport-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: dir.appending(path: "Sources/Core"),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: dir) }
        try "import Foundation\nimport AppLib\n"
            .write(
                to: dir.appending(path: "Sources/Core/Core.swift"),
                atomically: true,
                encoding: .utf8
            )
        let importDiags = PackagePolicy.auditDeclaredImports(in: dir, dump: dump)
        #expect(importDiags.count == 1)
        #expect(importDiags[0].message.contains("imports 'AppLib'"))
    }

    @Test("MetricRatchet enforces monotonic ceilings, exact suppression counts, and // SAFETY: comments")
    func metricRatchetAndSafety() throws {
        let budget = MetricRatchet.parseTSV(
            """
            # target\tunsafe\tsuppressions
            TargetA\t5\t2
            TargetB\t0\t0
            """
        )
        let diags = MetricRatchet.evaluate(
            measured: [
                "TargetA": (primary: 4, secondary: 2),  // fell safely, exact suppression match
                "TargetB": (primary: 1, secondary: 0),  // rose above 0!
                "TargetC": (primary: 2, secondary: 0)  // unlisted!
            ],
            budget: budget
        )
        #expect(diags.count == 2)
        #expect(diags.contains { $0.message.contains("TargetB") })
        #expect(diags.contains { $0.message.contains("TargetC") })

        let dir = FileManager.default.temporaryDirectory.appending(path: "ProjectKitSafety-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appending(path: "Sources/S"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = """
            // SAFETY: synchronized by internal lock
            final class Good: @unchecked Sendable {}
            final class Bad: @unchecked Sendable {}
            """
        try src.write(to: dir.appending(path: "Sources/S/Box.swift"), atomically: true, encoding: .utf8)
        let scan = MetricRatchet.scanUnsafeSuppressions(in: dir, safetyLookback: 1)
        #expect(scan.countsByFile["Sources/S/Box.swift"] == 2)
        #expect(scan.missingSafety.count == 1)
        #expect(scan.missingSafety[0].line == 3)
    }

    @Test("RecordNumbering catches duplicate ADR/roadmap numbers and broken supersedes links")
    func recordNumbering() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ProjectKitRecords-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appending(path: "docs/adr"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        try "---\nstatus: superseded\nsuperseded-by: ADR-0002\n---\n"
            .write(
                to: dir.appending(path: "docs/adr/0001-old.md"),
                atomically: true,
                encoding: .utf8
            )
        try "---\nstatus: accepted\n---\n"
            .write(
                to: dir.appending(path: "docs/adr/0002-new.md"),
                atomically: true,
                encoding: .utf8
            )
        try "---\nstatus: accepted\n---\n"
            .write(
                to: dir.appending(path: "docs/adr/0002-dup.md"),
                atomically: true,
                encoding: .utf8
            )
        let diags = RecordNumbering.check(
            in: dir,
            rules: [.init(directory: "docs/adr", style: .fourDigit, checkADRFrontMatter: true)]
        )
        #expect(diags.contains { $0.message.contains("duplicate record number '0002'") })
        #expect(diags.contains { $0.message.contains("does not cite ADR-0001") })
        #expect(RecordNumbering.nextFourDigitNumber(in: dir, directory: "docs/adr") == "0003")
    }
}
