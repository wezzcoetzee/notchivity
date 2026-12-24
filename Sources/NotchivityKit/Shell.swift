import Foundation

public struct ShellError: Error, CustomStringConvertible {
    public let description: String
}

/// Set by the timeout timer and read after the process has exited.
private final class TimedOut: @unchecked Sendable {
    nonisolated(unsafe) var value = false
}

/// Lets the first of two racing callers win.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        defer { claimed = true }
        return !claimed
    }
}

public enum Shell {
    /// Runs a command to completion and returns stdout, throwing stderr on a non-zero exit. Cancelling
    /// the task terminates the process and throws `CancellationError`.
    public static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 60) async throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = (searchPath + [env["PATH"] ?? "/usr/bin:/bin"]).joined(separator: ":")
        process.environment = env
        let timedOut = TimedOut()
        let stdout = Pipe(), stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        let output = drain(stdout)
        let errors = drain(stderr)
        let timeoutWork = DispatchWorkItem {
            if process.isRunning {
                timedOut.value = true
                stop(process)
            }
        }
        defer { timeoutWork.cancel() }
        // The handler must be in place before launch: a fast command can exit before we
        // would otherwise get to register it, and the continuation would never resume.
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                process.terminationHandler = { _ in continuation.resume() }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    // No child holds the write ends, so close them or the drains wait for EOF forever.
                    try? stdout.fileHandleForWriting.close()
                    try? stderr.fileHandleForWriting.close()
                    continuation.resume(throwing: error)
                    return
                }
                // Cancelled before the process existed: the handler below found nothing to stop.
                if Task.isCancelled { stop(process) }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timeoutWork)
            }
        } onCancel: {
            if process.isRunning { stop(process) }
        }
        // A grandchild holding the pipe open would keep EOF from arriving, so the reader gets 2s.
        let out = await withCheckedContinuation { (continuation: CheckedContinuation<Data, Never>) in
            let once = Once()
            let eofTimeout = DispatchWorkItem {
                if once.claim() { continuation.resume(returning: Data()) }
            }
            Task.detached {
                let data = await output.value
                eofTimeout.cancel()
                if once.claim() { continuation.resume(returning: data) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2, execute: eofTimeout)
        }
        try Task.checkCancellation()
        guard !timedOut.value else { throw ShellError(description: "timed out") }
        guard process.terminationStatus == 0 else {
            let message = String(decoding: await errors.value, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw ShellError(description: message.isEmpty ? "\(executable) exited \(process.terminationStatus)" : message)
        }
        return out
    }

    /// SIGTERM, then SIGKILL 2s later for a child that ignored it, so a stuck process cannot hang the caller.
    private static func stop(_ process: Process) {
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    /// Reads a pipe to EOF on a GCD thread. A blocking read inside a Task would hold one of
    /// Swift concurrency's few cooperative threads for as long as the command runs.
    private static func drain(_ pipe: Pipe) -> Task<Data, Never> {
        Task {
            await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    let handle = pipe.fileHandleForReading
                    defer { try? handle.close() }
                    continuation.resume(returning: (try? handle.readToEnd()) ?? Data())
                }
            }
        }
    }

    /// Where CLIs live when the app is launched from Finder with a bare PATH: Homebrew, Claude Code's
    /// native installer (`~/.local/bin`) or its older local install, MacPorts or Nix.
    static let searchPath: [String] = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/.claude/local", "/opt/local/bin",
            "\(home)/.nix-profile/bin", "/usr/bin", "/bin",
        ]
    }()

    /// Whether `brew install` can work here.
    public static var hasHomebrew: Bool {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].contains { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Resolves a command name through `searchPath`, falling back to the bare name.
    public static func which(_ name: String) -> String {
        for dir in searchPath {
            let path = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return name
    }

    public static let offline = "GitHub unreachable"
    public static let timedOut = "GitHub timed out"
    public static let signedOut = "GitHub CLI not signed in"
    public static let ssoRequired = "authorize SSO for gh"
    public static let notInstalled = "GitHub CLI not installed"

    /// `Process.run` fails with "no such file" when the executable is not there.
    private static func isMissingExecutable(_ error: Error) -> Bool {
        let error = error as NSError
        return (error.domain == NSCocoaErrorDomain && [CocoaError.fileNoSuchFile, .fileReadNoSuchFile].contains(CocoaError.Code(rawValue: error.code)))
            || (error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT))
    }

    /// One short line for the notch. Raw stderr and URLError text stay in logs and `--doctor`.
    public static func summary(_ error: Error, fallback: String) -> String {
        if let shell = error as? ShellError {
            let text = shell.description.lowercased()
            if text == "timed out" { return timedOut }
            if text.contains("saml") { return ssoRequired }
            if text.contains("gh auth login") || text.contains("not logged in") { return signedOut }
            let offlineHints = ["error connecting to", "no such host", "dial tcp", "could not resolve", "network is unreachable"]
            if offlineHints.contains(where: text.contains) { return offline }
        }
        if isMissingExecutable(error) { return notInstalled }
        if let url = error as? URLError { return url.code == .timedOut ? timedOut : offline }
        return fallback
    }
}
