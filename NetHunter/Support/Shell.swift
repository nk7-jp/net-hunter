import Foundation

struct ShellResult {
    let status: Int32
    let output: String
}

enum Shell {
    /// Runs a command to the end and returns everything it printed (stdout and stderr).
    static func run(_ path: String, _ arguments: [String]) async -> ShellResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: ShellResult(status: -1, output: error.localizedDescription))
                    return
                }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: ShellResult(status: process.terminationStatus,
                                                           output: String(decoding: data, as: UTF8.self)))
            }
        }
    }
}

/// A long-running command (such as ping) whose output arrives line by line on the main thread.
final class StreamingProcess {
    private let process = Process()
    private let pipe = Pipe()
    private var buffer = Data()

    init(path: String, arguments: [String],
         onLine: @escaping (String) -> Void,
         onExit: @escaping (Int32) -> Void) {
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self else { return }
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            self.buffer.append(data)
            while let range = self.buffer.firstRange(of: Data([0x0A])) {
                let lineData = self.buffer.subdata(in: self.buffer.startIndex..<range.lowerBound)
                self.buffer.removeSubrange(self.buffer.startIndex..<range.upperBound)
                let line = String(decoding: lineData, as: UTF8.self)
                DispatchQueue.main.async { onLine(line) }
            }
        }
        process.terminationHandler = { p in
            let status = p.terminationStatus
            DispatchQueue.main.async { onExit(status) }
        }
    }

    func start() throws { try process.run() }

    func stop() {
        if process.isRunning { process.interrupt() }
    }

    var isRunning: Bool { process.isRunning }
}
