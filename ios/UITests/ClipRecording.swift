import Foundation

enum ClipRecording {
    static func mark(
        _ phase: String,
        directory: URL = FileManager.default.temporaryDirectory,
        startTimeout: TimeInterval = 60
    ) throws {
        guard let separator = phase.lastIndex(of: "-"),
              let clips = ProcessInfo.processInfo.environment["TAILTERM_CLIPS"],
              clips.split(separator: ",").contains(phase[..<separator]) else { return }

        try Data().write(to: directory.appendingPathComponent("tailterm-" + phase))
        guard phase.hasSuffix("-start") else { return }

        let stem = "tailterm-" + phase[..<separator]
        let ready = directory.appendingPathComponent(stem + "-ready")
        let unavailable = directory.appendingPathComponent(stem + "-unavailable")
        let process = ProcessInfo.processInfo
        let deadline = process.systemUptime + startTimeout
        while !FileManager.default.fileExists(atPath: ready.path),
              !FileManager.default.fileExists(atPath: unavailable.path) {
            let remaining = deadline - process.systemUptime
            guard remaining > 0 else {
                // The host reports the missing clip after xcodebuild ends.
                try Data().write(to: unavailable)
                return
            }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: min(0.1, remaining)))
        }
    }
}
