public import Foundation

/// Deterministic, sorted file tree enumeration with glob-based include/exclude filtering.
public enum SourceWalker {
    /// Default directories skipped during source walks.
    public static let defaultSkipDirectories: Set<String> = [
        ".git", ".build", ".swiftpm", "DerivedData", "node_modules", ".lake", ".venv"
    ]

    /// Returns sorted repository-relative POSIX paths of regular files under `root` matching `include`
    /// (default: all files) and not matching `exclude`.
    public static func files(
        in root: URL,
        include: [String] = [],
        exclude: [String] = [],
        extensions: Set<String>? = nil,
        skipDirectories: Set<String> = defaultSkipDirectories
    ) -> [String] {
        let base = root.standardizedFileURL
        let basePath = base.path.hasSuffix("/") ? base.path : base.path + "/"
        guard
            let enumerator = FileManager.default.enumerator(
                at: base,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
                options: []
            )
        else { return [] }

        var results: [String] = []
        while let item = enumerator.nextObject() as? URL {
            let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            if values?.isDirectory == true {
                if skipDirectories.contains(item.lastPathComponent) {
                    enumerator.skipDescendants()
                }
                continue
            }
            guard values?.isRegularFile == true else { continue }
            let full = item.standardizedFileURL.path
            guard full.hasPrefix(basePath) else { continue }
            let rel = String(full.dropFirst(basePath.count))
            if let extensions, !extensions.contains(item.pathExtension) { continue }
            if !include.isEmpty && !GlobMatcher.matchesAny(rel, patterns: include) { continue }
            if !exclude.isEmpty && GlobMatcher.matchesAny(rel, patterns: exclude) { continue }
            results.append(rel)
        }
        return results.sorted()
    }
}
