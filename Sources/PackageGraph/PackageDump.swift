public import Foundation
internal import ProjectCore
internal import RatchetCore

/// Decoded model of `swift package dump-package` JSON output.
public struct PackageDump: Sendable, Equatable {
    public struct Dependency: Sendable, Equatable {
        public var identity: String
        public var location: String?
        public var isLocal: Bool
        public var requirementKind: RequirementKind
        public var requirementValue: String?

        public enum RequirementKind: String, Sendable, Equatable {
            case range
            case exact
            case revision
            case branch
            case local
            case unknown
        }

        public init(
            identity: String,
            location: String? = nil,
            isLocal: Bool = false,
            requirementKind: RequirementKind = .unknown,
            requirementValue: String? = nil
        ) {
            self.identity = identity
            self.location = location
            self.isLocal = isLocal
            self.requirementKind = requirementKind
            self.requirementValue = requirementValue
        }
    }

    public struct TargetDependency: Sendable, Equatable {
        public var name: String
        public var package: String?
        public var isProduct: Bool

        public init(name: String, package: String? = nil, isProduct: Bool = false) {
            self.name = name
            self.package = package
            self.isProduct = isProduct
        }
    }

    public struct Target: Sendable, Equatable {
        public var name: String
        public var type: String
        public var path: String?
        public var dependencies: [TargetDependency]

        public init(name: String, type: String, path: String? = nil, dependencies: [TargetDependency] = []) {
            self.name = name
            self.type = type
            self.path = path
            self.dependencies = dependencies
        }

        /// Default directory relative to the package root when `path` is not explicitly specified.
        public var resolvedDirectory: String {
            if let path { return path }
            switch type {
                case "test": return "Tests/\(name)"
                case "plugin": return "Plugins/\(name)"
                default: return "Sources/\(name)"
            }
        }
    }

    public var name: String
    public var dependencies: [Dependency]
    public var targets: [Target]

    public init(name: String, dependencies: [Dependency] = [], targets: [Target] = []) {
        self.name = name
        self.dependencies = dependencies
        self.targets = targets
    }

    /// Runs `swift package dump-package` in `packageRoot` and decodes the resulting JSON.
    public static func load(in packageRoot: URL) throws -> PackageDump {
        let result = try SubprocessRunner.run(
            "swift",
            arguments: ["package", "dump-package"],
            workingDirectory: packageRoot
        )
        guard result.succeeded else {
            throw NSError(
                domain: "ProjectKit.PackageDump",
                code: Int(result.exitCode),
                userInfo: [NSLocalizedDescriptionKey: "swift package dump-package failed: \(result.stderrString)"]
            )
        }
        return try parse(data: result.stdout)
    }

    /// Parses raw `swift package dump-package` JSON data.
    public static func parse(data: Data) throws -> PackageDump {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(
                domain: "ProjectKit.PackageDump",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "dump-package root is not a JSON object"]
            )
        }
        let name = (root["name"] as? String) ?? ""
        let rawDeps = (root["dependencies"] as? [[String: Any]]) ?? []
        let deps = rawDeps.compactMap(parseDependency)
        let rawTargets = (root["targets"] as? [[String: Any]]) ?? []
        let targets = rawTargets.map(parseTarget)
        return PackageDump(name: name, dependencies: deps, targets: targets)
    }

    private static func parseDependency(_ obj: [String: Any]) -> Dependency? {
        if let scList = obj["sourceControl"] as? [[String: Any]], let sc = scList.first {
            let identity = (sc["identity"] as? String) ?? ""
            var url: String?
            if let loc = sc["location"] as? [String: Any],
                let remote = loc["remote"] as? [[String: Any]],
                let first = remote.first
            {
                url = first["urlString"] as? String
            }
            var kind: Dependency.RequirementKind = .unknown
            var value: String?
            if let req = sc["requirement"] as? [String: Any] {
                if let rev = req["revision"] as? [String], let first = rev.first {
                    kind = .revision
                    value = first
                } else if let br = req["branch"] as? [String], let first = br.first {
                    kind = .branch
                    value = first
                } else if let exact = req["exact"] as? [String], let first = exact.first {
                    kind = .exact
                    value = first
                } else if let range = req["range"] as? [[String: Any]], let first = range.first {
                    kind = .range
                    value = first["lowerBound"] as? String
                }
            }
            return Dependency(
                identity: identity,
                location: url,
                isLocal: false,
                requirementKind: kind,
                requirementValue: value
            )
        }
        if let fsList = obj["fileSystem"] as? [[String: Any]], let fs = fsList.first {
            let identity = (fs["identity"] as? String) ?? ""
            let path = fs["path"] as? String
            return Dependency(
                identity: identity,
                location: path,
                isLocal: true,
                requirementKind: .local,
                requirementValue: path
            )
        }
        return nil
    }

    private static func parseTarget(_ obj: [String: Any]) -> Target {
        let name = (obj["name"] as? String) ?? ""
        let type = (obj["type"] as? String) ?? "regular"
        let path = obj["path"] as? String
        let rawDeps = (obj["dependencies"] as? [[String: Any]]) ?? []
        var deps: [TargetDependency] = []
        for entry in rawDeps {
            if let arr = entry["byName"] as? [Any], let first = arr.first as? String {
                deps.append(TargetDependency(name: first, package: nil, isProduct: false))
            } else if let arr = entry["target"] as? [Any], let first = arr.first as? String {
                deps.append(TargetDependency(name: first, package: nil, isProduct: false))
            } else if let arr = entry["product"] as? [Any], arr.count >= 2,
                let prod = arr[0] as? String, let pkg = arr[1] as? String
            {
                deps.append(TargetDependency(name: prod, package: pkg, isProduct: true))
            }
        }
        return Target(name: name, type: type, path: path, dependencies: deps)
    }
}
