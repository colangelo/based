import Foundation

/// Formats a Justfile with the `just` command line tool: `just --dump` prints the file as `just --fmt` would write it.
enum JustFormatter {
    /// Where `just` is usually installed; an app started from the Dock has no shell PATH to search.
    private static let candidates = ["/opt/homebrew/bin/just", "/usr/local/bin/just", "/usr/bin/just"]
        + ["~/.cargo/bin/just", "~/.local/bin/just", "~/bin/just"].map { NSString(string: $0).expandingTildeInPath }

    static var executable: URL? {
        candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(filePath: $0) }
    }

    /// The formatted text, or `nil` if `just` is missing, fails (a syntax error) or takes over two seconds.
    static func format(_ justfile: URL) -> String? {
        guard let executable else { return nil }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--justfile", justfile.path, "--working-directory", justfile.deletingLastPathComponent().path, "--dump"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return nil }
        // Read while it runs, so a large file can't fill the pipe and stall it.
        var data = Data()
        let reader = DispatchQueue.global(qos: .userInitiated)
        let read = DispatchSemaphore(value: 0)
        reader.async {
            data = output.fileHandleForReading.readDataToEndOfFile()
            read.signal()
        }
        guard done.wait(timeout: .now() + 2) == .success else {
            process.terminate()
            return nil
        }
        read.wait()
        guard process.terminationStatus == 0, !data.isEmpty else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
