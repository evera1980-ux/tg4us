import Foundation
import OSLog

final class AILogger {
    static let shared = AILogger()

    private let osLogger = Logger(subsystem: "com.tg4us.client", category: "AI")
    private let queue = DispatchQueue(label: "com.tg4us.ai.logger")
    private let logFileURL: URL
    private let maxFileSizeBytes: UInt64 = 2 * 1024 * 1024 // 2 MB

    private static let timestampFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return df
    }()

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let logsDir = docs.appendingPathComponent("logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        logFileURL = logsDir.appendingPathComponent("tg4us_ai.log")
    }

    func log(_ level: String = "INFO", _ message: String) {
        let sanitized = redactSecrets(message)
        let ts = Self.timestampFormatter.string(from: Foundation.Date())
        let line = "[\(ts)] [\(level)] \(sanitized)\n"

        switch level {
        case "ERROR":
            osLogger.error("\(sanitized, privacy: .public)")
        case "WARN":
            osLogger.warning("\(sanitized, privacy: .public)")
        default:
            osLogger.info("\(sanitized, privacy: .public)")
        }

        queue.async { [logFileURL, maxFileSizeBytes] in
            if let attrs = try? FileManager.default.attributesOfItem(atPath: logFileURL.path),
               let size = attrs[.size] as? UInt64,
               size > maxFileSizeBytes {
                let backupURL = logFileURL.deletingLastPathComponent().appendingPathComponent("tg4us_ai.prev.log")
                try? FileManager.default.removeItem(at: backupURL)
                try? FileManager.default.moveItem(at: logFileURL, to: backupURL)
            }

            if !FileManager.default.fileExists(atPath: logFileURL.path) {
                FileManager.default.createFile(atPath: logFileURL.path, contents: nil)
            }

            if let handle = try? FileHandle(forWritingTo: logFileURL),
               let data = line.data(using: .utf8) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                try? handle.close()
            }
        }
    }

    func readRecentLogs(maxLines: Int = 200) -> String {
        queue.sync {
            guard let content = try? String(contentsOf: logFileURL, encoding: .utf8) else {
                return "暂无日志记录。"
            }
            let lines = content.components(separatedBy: .newlines).filter { !$0.isEmpty }
            return lines.suffix(maxLines).joined(separator: "\n")
        }
    }

    func clearLogs() {
        queue.sync {
            try? FileManager.default.removeItem(at: logFileURL)
        }
    }

    private func redactSecrets(_ input: String) -> String {
        var result = input
        let patterns = [
            "nvapi-[A-Za-z0-9_-]+",
            "sk-[A-Za-z0-9_-]+"
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(result.startIndex..., in: result)
                result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "[REDACTED_KEY]")
            }
        }
        return result
    }
}
