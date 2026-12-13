# ProjectKit

Zero-dependency Swift 6 workspace foundation shared by `swift-ci` and `AnalyzerKit`.

## Modules

- **`ProjectCore`**: deterministic `SourceWalker`, `GlobMatcher`, iterative `SwiftLexing` (comment/string stripping and `import` extraction), and GCD-free `SubprocessRunner`.
- **`PackageGraph`**: `swift package dump-package` decoder (`PackageDump`) and declarative `PackagePolicy` gates (target layering DAG, canonical SwiftSettings, dependency pinning, forbidden dependencies, and pure-Swift declared-import audit).
- **`SourceRules`**: comment/string-aware `SourceRuleEngine` with built-in family presets (`no-gcd`, `no-traps`, `no-swift-regex`, `no-strtod`, `no-work-markers`, `no-as-any`, `no-unsafely-unwrapped`), custom `forbid`/`require-per-file`/`max-lines` rules, and SwiftLint `custom_rules:` YAML projection.
- **`RatchetCore`**: canonical `ProjectDiagnostic` (plain & GitHub Actions annotations), `MetricRatchet` (monotonic budgets, exact suppression counts, SE-0458 `// SAFETY:` census), and `RecordNumbering` (`docs/adr`, `docs/roadmap`, `docs/diary`).
- **`ProjectKit`**: umbrella module re-exporting all four libraries.
