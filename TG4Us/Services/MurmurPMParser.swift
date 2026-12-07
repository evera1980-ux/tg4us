import Foundation

enum MurmurPMParser {
    static let botUserId: Int64 = 9015893910

    struct ParsedBotItem {
        let externalRef: String
        let title: String
        let status: MemoryEventStatus
        let summary: String
        let dueDate: String?
    }

    enum Disposition {
        case ignore(reason: String)
        case structured([ParsedBotItem])
        case passToLLM
    }

    static func isBotMessage(_ msg: MessageItem) -> Bool {
        msg.senderUserId == botUserId || msg.senderName == "Murmur PM"
    }

    static func classifyAndParse(_ msg: MessageItem) -> Disposition {
        guard isBotMessage(msg) else { return .passToLLM }
        let text = msg.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .ignore(reason: "empty") }

        // 1. Ignore bot acks, intro, parked/wiki dumps, and tag notifications
        let ignorePrefixes = [
            "Got it.",
            "Hi team, I'm the Murmur PM bot",
            "Parked and ideas",
            "The wiki,",
            "Worth writing in the wiki"
        ]
        if ignorePrefixes.contains(where: { text.hasPrefix($0) }) {
            return .ignore(reason: "ack/parked/wiki")
        }
        if text.contains("Saved.") && text.count < 120 {
            return .ignore(reason: "saved_ack")
        }
        if text.hasPrefix("@") && text.contains("you were tagged:") {
            return .ignore(reason: "tag_notification")
        }
        if text.hasPrefix("📈 Signups") {
            return .ignore(reason: "metrics_broadcast")
        }

        // 2. Parse Morning brief / Daily Sync / GTM Weekly / single I-xxx cards
        let isBriefOrSync = text.hasPrefix("Morning brief") ||
                            text.hasPrefix("Murmur Daily Sync") ||
                            text.hasPrefix("Murmur GTM Weekly")
        let hasIssueId = firstIssueRef(in: text) != nil

        if isBriefOrSync || hasIssueId {
            let items = parseStructuredItems(from: text)
            if !items.isEmpty {
                return .structured(items)
            }
        }

        return .passToLLM
    }

    /// Returns a compact header label for long Murmur PM messages so ChatDetailView can collapse them.
    static func collapsibleHeader(for msg: MessageItem) -> String? {
        guard isBotMessage(msg) else { return nil }
        let lines = msg.text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard lines.count > 8 else { return nil }
        let firstLine = lines.first ?? "Murmur PM 播报"
        let issueCount = allIssueRefs(in: msg.text).count
        if issueCount > 0 {
            return "\(firstLine)（含 \(issueCount) 个编号事项 · 共 \(lines.count) 行）"
        }
        return "\(firstLine)（共 \(lines.count) 行）"
    }

    // MARK: - Internal Parsing

    private static func parseStructuredItems(from text: String) -> [ParsedBotItem] {
        let lines = text.components(separatedBy: .newlines)
        var currentSection = ""
        var results: [ParsedBotItem] = []

        // Single-card format:
        // Line 1: "No owner yet · ... " or "Review ... · Owner"
        // Line 2/3: "I-319 · in Christmas"
        if !text.hasPrefix("Morning brief"),
           !text.hasPrefix("Murmur Daily Sync"),
           !text.hasPrefix("Murmur GTM Weekly"),
           let ref = firstIssueRef(in: text) {
            let firstLine = lines.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ref
            let cleanTitle = firstLine
                .replacingOccurrences(of: "No owner yet · ", with: "")
                .components(separatedBy: " · ").first ?? firstLine
            let status: MemoryEventStatus
            if text.contains("said yes: it is theirs") || text.contains("has it") {
                status = .inProgress
            } else {
                status = .open
            }
            return [ParsedBotItem(
                externalRef: ref,
                title: String(cleanTitle.prefix(80)),
                status: status,
                summary: text.replacingOccurrences(of: "\n", with: " "),
                dueDate: extractDueDate(from: text)
            )]
        }

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            // Track section headers
            let sectionHeaders = [
                "Tasks due", "New tasks", "Nudged", "Questions",
                "Any updates or timeline?", "Please check", "Decisions", "Tasks"
            ]
            if sectionHeaders.contains(where: { line.hasPrefix($0) }) || line.hasPrefix("Since ") {
                currentSection = line
                continue
            }

            // Match numbered lines ending or containing I-xxx
            guard let ref = firstIssueRef(in: line),
                  line.first?.isNumber == true else {
                continue
            }

            var body = line
            if let dotRange = body.range(of: ". ") {
                body = String(body[dotRange.upperBound...])
            }

            let status: MemoryEventStatus
            if body.hasPrefix("Done:") || body.hasPrefix("Decided:") || currentSection.hasPrefix("Decisions") {
                status = .resolved
            } else if body.contains("At risk") || body.contains("late since") {
                status = .blocked
            } else if currentSection.hasPrefix("Tasks due") || currentSection.hasPrefix("Nudged") || body.contains("took it") {
                status = .inProgress
            } else {
                status = .open
            }

            var cleanTitle = body
            for prefix in ["New: ", "Done: ", "Decided: ", "At risk? ", "What is it? "] {
                if cleanTitle.hasPrefix(prefix) {
                    cleanTitle = String(cleanTitle.dropFirst(prefix.count))
                }
            }
            cleanTitle = cleanTitle.components(separatedBy: " · ").first ?? cleanTitle
            cleanTitle = cleanTitle.replacingOccurrences(of: ref, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            if cleanTitle.isEmpty {
                cleanTitle = ref
            }

            results.append(ParsedBotItem(
                externalRef: ref,
                title: String(cleanTitle.prefix(80)),
                status: status,
                summary: body,
                dueDate: extractDueDate(from: body)
            ))
        }

        return results
    }

    private static func firstIssueRef(in text: String) -> String? {
        allIssueRefs(in: text).first
    }

    private static func allIssueRefs(in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "\\bI-\\d+\\b") else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            Range(match.range, in: text).map { String(text[$0]) }
        }
    }

    private static func extractDueDate(from text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "\\b(?:due|late since|by)\\s+([A-Za-z]{3}\\s+\\d{1,2}\\s+[A-Za-z]{3})\\b") else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let capture = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[capture])
    }
}
