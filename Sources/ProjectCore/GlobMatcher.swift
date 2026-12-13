/// Path glob matcher supporting `*`, `?`, `**`, and leading `/` root-anchoring.
public enum GlobMatcher {
    /// Returns `true` iff `path` (POSIX relative path) matches `pattern`.
    public static func matches(_ path: String, pattern: String) -> Bool {
        let normalizedPath = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
        let anchored = pattern.hasPrefix("/")
        let cleanPattern = anchored ? String(pattern.dropFirst()) : pattern
        let pathSegments = normalizedPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let patSegments = cleanPattern.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        return matchSegments(pathSegments, patSegments)
    }

    /// Returns `true` iff `path` matches any pattern in `patterns`.
    public static func matchesAny(_ path: String, patterns: [String]) -> Bool {
        patterns.contains { matches(path, pattern: $0) }
    }

    private static func matchSegments(_ path: [String], _ pattern: [String]) -> Bool {
        let m = path.count
        let n = pattern.count
        var dp = Array(repeating: Array(repeating: false, count: n + 1), count: m + 1)
        dp[0][0] = true
        for j in 1 ... n where pattern[j - 1] == "**" {
            dp[0][j] = dp[0][j - 1]
        }
        guard m > 0 else { return dp[0][n] }
        for i in 1 ... m {
            for j in 1 ... n {
                if pattern[j - 1] == "**" {
                    dp[i][j] = dp[i][j - 1] || dp[i - 1][j]
                } else if dp[i - 1][j - 1] && matchSegment(path[i - 1], pattern[j - 1]) {
                    dp[i][j] = true
                }
            }
        }
        return dp[m][n]
    }

    private static func matchSegment(_ text: String, _ pattern: String) -> Bool {
        let s = Array(text)
        let p = Array(pattern)
        var si = 0
        var pi = 0
        var starIdx = -1
        var matchIdx = 0
        while si < s.count {
            if pi < p.count && (p[pi] == "?" || p[pi] == s[si]) {
                si += 1
                pi += 1
            } else if pi < p.count && p[pi] == "*" {
                starIdx = pi
                matchIdx = si
                pi += 1
            } else if starIdx != -1 {
                pi = starIdx + 1
                matchIdx += 1
                si = matchIdx
            } else {
                return false
            }
        }
        while pi < p.count && p[pi] == "*" { pi += 1 }
        return pi == p.count
    }
}
