import Foundation

enum OperationCommandLogContext {
    @TaskLocal static var current: OperationCommandLog?
}

final class OperationCommandLog: @unchecked Sendable {
    private let lock = NSLock()
    private var value = ""
    static let limit = 32_768
    static let truncationMarker = "\n[Log output truncated]\n"
    private static let flagPattern = try! NSRegularExpression(
        pattern: #"(?i)(--(?:password|secret|token|api-key|access-token|authorization|signature)(?:=|\s+))\S+"#)
    private var truncated = false

    /// A character can contain arbitrarily many scalars. Bound retained UTF-8
    /// storage and stop on a scalar boundary so the truncation marker always fits.
    static func prefix(_ text: String, maximumBytes: Int) -> String {
        let bytes = text.utf8
        guard bytes.count > maximumBytes else { return text }
        var end = bytes.index(bytes.startIndex, offsetBy: maximumBytes)
        while end > bytes.startIndex, bytes[end] & 0xC0 == 0x80 {
            bytes.formIndex(before: &end)
        }
        return String(decoding: bytes[..<end], as: UTF8.self)
    }

    private static func redacted(_ message: String) -> String {
        let flags = message.contains("--") ? flagPattern.stringByReplacingMatches(
            in: message, range: NSRange(message.startIndex..., in: message), withTemplate: "$1<redacted>") : message
        return DiagnosticRedactor.redact(flags)
    }

    /// Commands can return megabytes of progress before a final failure. Keep
    /// the last complete lines, excluding any partial line at the cut.
    static func errorSummary(_ message: String) -> String {
        let bytes = message.utf8
        let excerpt: String
        if bytes.count > 2_000 {
            // Leave room for the marker within the diagnostic redactor's limit.
            let tail = bytes.suffix(1_900)
            if let newline = tail.firstIndex(where: { $0 == 10 || $0 == 13 }),
               tail.index(after: newline) != tail.endIndex {
                excerpt = "…\n" + String(decoding: tail[tail.index(after: newline)...], as: UTF8.self)
            } else if bytes.count <= 8_192 {
                excerpt = message
            } else {
                // Do not retain part of a potentially sensitive, unbroken token.
                let head = bytes.prefix(8_192)
                guard let space = head.lastIndex(of: 32) else {
                    return "The command failed. Its output was too long to display."
                }
                excerpt = String(decoding: head[..<space], as: UTF8.self) + "…"
            }
        } else {
            excerpt = message
        }
        return prefix(redacted(excerpt), maximumBytes: 4_096)
    }

    func append(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        let remaining = Self.limit - Self.truncationMarker.utf8.count - value.utf8.count
        guard remaining > 0 else { truncated = true; return }
        let line = Self.redacted(message) + "\n"
        if line.utf8.count > remaining {
            value += Self.prefix(line, maximumBytes: remaining)
            truncated = true
        } else {
            value += line
        }
        if message.utf8.count > 2_000 && message.prefix(2_001).count > 2_000 { truncated = true }
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return truncated ? value + Self.truncationMarker : value
    }

    func appendTerminalOutput(outputURL: URL, statusURL: URL) {
        let status = TerminalCommandFiles.status(at: statusURL).map(String.init)
        append("Terminal exit status: \(status ?? "not reported")")
        guard let output = try? TerminalCommandFiles.readOutput(at: outputURL, maximumBytes: 8_192) else {
            append("Terminal output unavailable")
            return
        }
        append(String(decoding: output.displayData, as: UTF8.self))
    }
}
