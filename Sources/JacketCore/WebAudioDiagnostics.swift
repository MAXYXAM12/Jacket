import Foundation

/// File logger for the live web-audio chain.
///
/// The two IOProcs must never allocate or touch the file system, so they only
/// bump integer counters; `startReporting` turns those into one line per second
/// on a background queue. The result lives at
/// `~/Library/Application Support/Jacket/webdsp.log` and is the only way to see
/// what the real device format was — the offline `--webdsp` check cannot.
public final class WebAudioDiagnostics: @unchecked Sendable {
    public static let shared = WebAudioDiagnostics()

    private let queue = DispatchQueue(label: "app.jacket.webdsp.log")
    private let url: URL
    private var handle: FileHandle?

    private init() {
        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Jacket", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("webdsp.log")
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: url)
        handle?.seekToEndOfFile()
    }

    public var path: String { url.path }

    public func line(_ text: String) {
        queue.async { [weak self] in
            guard let self, let handle = self.handle else { return }
            let stamp = Self.formatter.string(from: Date())
            handle.write(Data(("[\(stamp)] " + text + "\n").utf8))
        }
    }

    /// Truncates the file so a single reproduction is easy to read.
    public func reset() {
        queue.sync { [weak self] in
            guard let self, let handle = self.handle else { return }
            try? handle.truncate(atOffset: 0)
            handle.seek(toFileOffset: 0)
        }
    }

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()
}

/// Counters shared between the real-time callbacks and the reporting timer.
/// Every field is written by exactly one thread and read for display only, so
/// plain ints are enough (no torn reads of Int64 on arm64).
public final class WebAudioCounters: @unchecked Sendable {
    public var inputFrames: Int64 = 0
    public var outputFrames: Int64 = 0
    public var underrunFrames: Int64 = 0
    public var overrunFrames: Int64 = 0
    public var inputBuffers = 0
    public var inputChannels = 0
    public var outputBuffers = 0
    public var outputChannels = 0
    public var bufferSize = 0
    public var callbackCount: Int64 = 0
    public init() {}
}
