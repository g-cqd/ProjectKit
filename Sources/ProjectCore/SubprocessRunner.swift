public import Foundation

/// Result of executing an external process.
public struct SubprocessResult: Sendable, Equatable {
    public var exitCode: Int32
    public var stdout: Data
    public var stderr: Data

    public init(exitCode: Int32, stdout: Data, stderr: Data) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }

    public var stdoutString: String { String(decoding: stdout, as: UTF8.self) }
    public var stderrString: String { String(decoding: stderr, as: UTF8.self) }
    public var succeeded: Bool { exitCode == 0 }
}

/// Safe subprocess execution that drains stdout and stderr concurrently without GCD so large outputs
/// never deadlock pipes on macOS or Linux.
public enum SubprocessRunner {
    private final class PipeDrain: @unchecked Sendable {
        private let condition = NSCondition()
        private var finished = false
        private var data = Data()

        func start(reading handle: FileHandle) {
            Thread.detachNewThread {
                let bytes = handle.readDataToEndOfFile()
                self.condition.lock()
                self.data = bytes
                self.finished = true
                self.condition.signal()
                self.condition.unlock()
            }
        }

        func wait() -> Data {
            condition.lock()
            while !finished { condition.wait() }
            let result = data
            condition.unlock()
            return result
        }
    }

    /// Runs `executable` (resolved via `/usr/bin/env` when not an absolute path) with `arguments` in `workingDirectory`.
    public static func run(
        _ executable: String,
        arguments: [String] = [],
        workingDirectory: URL? = nil,
        environment: [String: String]? = nil
    ) throws -> SubprocessResult {
        let process = Process()
        if executable.hasPrefix("/") {
            process.executableURL = URL(filePath: executable)
            process.arguments = arguments
        } else {
            process.executableURL = URL(filePath: "/usr/bin/env")
            process.arguments = [executable] + arguments
        }
        if let workingDirectory {
            process.currentDirectoryURL = workingDirectory
        }
        if let environment {
            var merged = ProcessInfo.processInfo.environment
            for (k, v) in environment { merged[k] = v }
            process.environment = merged
        }
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let errDrain = PipeDrain()
        try process.run()
        errDrain.start(reading: errPipe.fileHandleForReading)
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errDrain.wait()
        process.waitUntilExit()
        return SubprocessResult(exitCode: process.terminationStatus, stdout: outData, stderr: errData)
    }
}
