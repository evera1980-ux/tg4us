import Foundation

struct AIConfig: Equatable {
    var providerKind: AIProviderKind
    var baseURL: String
    var apiKey: String
    var model: String
    var embeddingModel: String
    var useAutoRouting: Bool

    static let `default` = AIConfig(
        providerKind: .nvidiaNIM,
        baseURL: AIProviderKind.nvidiaNIM.defaultBaseURL,
        apiKey: "",
        model: AIProviderKind.nvidiaNIM.defaultChatModel,
        embeddingModel: AIProviderKind.nvidiaNIM.defaultEmbeddingModel,
        useAutoRouting: true
    )

    var isValid: Bool {
        !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct AIExecutionOptions: Equatable {
    var includeImages: Bool = false
    var includeAudio: Bool = false
    var includeVideo: Bool = false

    var hasAnyMediaEnabled: Bool {
        includeImages || includeAudio || includeVideo
    }
}

struct ModelCallBanner: Equatable {
    let taskName: String
    let activeModel: String
    let fallbackFromModel: String?
    let isRunning: Bool
    let note: String?

    var displayText: String {
        if isRunning {
            if let from = fallbackFromModel {
                return "[\(taskName)] \(from) 不可用，已切换至 \(activeModel)..."
            }
            return "[\(taskName)] 正在调用 \(activeModel)..."
        } else {
            if let from = fallbackFromModel {
                return "[\(taskName)] 已自动从 \(from) 切换为 \(activeModel) 完成"
            }
            return "[\(taskName)] 由 \(activeModel) 完成"
        }
    }
}

enum EventStatus: String, Codable, CaseIterable {
    case open
    case inProgress = "in_progress"
    case blocked
    case resolved

    var displayLabel: String {
        switch self {
        case .open: return "待处理"
        case .inProgress: return "进行中"
        case .blocked: return "已阻塞"
        case .resolved: return "已解决"
        }
    }

    static func parse(_ raw: String?) -> EventStatus {
        switch (raw ?? "").lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
        case "in_progress", "inprogress", "doing", "active":
            return .inProgress
        case "blocked", "stuck":
            return .blocked
        case "resolved", "done", "completed", "closed":
            return .resolved
        default:
            return .open
        }
    }
}

struct ExtractedEvent: Codable, Identifiable, Equatable {
    var id: String { "\(title)-\(status.rawValue)" }
    let title: String
    let status: EventStatus
    let summary: String
    let participants: [String]
    let dueDate: String?
    let sourceMessageIds: [Int64]?

    enum CodingKeys: String, CodingKey {
        case title
        case status
        case summary
        case participants
        case dueDate = "due_date"
        case sourceMessageIds = "source_message_ids"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = (try? c.decode(String.self, forKey: .title)) ?? "未命名事件"
        let rawStatus = try? c.decode(String.self, forKey: .status)
        status = EventStatus.parse(rawStatus)
        summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
        participants = (try? c.decode([String].self, forKey: .participants)) ?? []
        dueDate = try? c.decodeIfPresent(String.self, forKey: .dueDate)
        sourceMessageIds = try? c.decodeIfPresent([Int64].self, forKey: .sourceMessageIds)
    }
}

struct ExtractedPersonFact: Codable, Identifiable, Equatable {
    var id: String { "\(userId ?? 0)-\(name)" }
    let userId: Int64?
    let name: String
    let roleOrState: String
    let keyContributions: [String]

    enum CodingKeys: String, CodingKey {
        case userId = "user_id"
        case name
        case roleOrState = "role_or_state"
        case keyContributions = "key_contributions"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let intId = try? c.decodeIfPresent(Int64.self, forKey: .userId) {
            userId = intId
        } else if let strId = try? c.decodeIfPresent(String.self, forKey: .userId), let parsed = Int64(strId) {
            userId = parsed
        } else {
            userId = nil
        }
        name = (try? c.decode(String.self, forKey: .name)) ?? "成员"
        roleOrState = (try? c.decode(String.self, forKey: .roleOrState)) ?? ""
        keyContributions = (try? c.decode([String].self, forKey: .keyContributions)) ?? []
    }
}

struct ChatAnalysisResult: Codable, Equatable {
    let overallSummary: String
    let events: [ExtractedEvent]
    let people: [ExtractedPersonFact]

    enum CodingKeys: String, CodingKey {
        case overallSummary = "overall_summary"
        case overallSummaryCamel = "overallSummary"
        case summary
        case overview
        case events
        case people
    }

    init(overallSummary: String, events: [ExtractedEvent], people: [ExtractedPersonFact]) {
        self.overallSummary = overallSummary
        self.events = events
        self.people = people
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let s1 = (try? c.decode(String.self, forKey: .overallSummary)) ?? ""
        let s2 = (try? c.decode(String.self, forKey: .overallSummaryCamel)) ?? ""
        let s3 = (try? c.decode(String.self, forKey: .summary)) ?? ""
        let s4 = (try? c.decode(String.self, forKey: .overview)) ?? ""
        overallSummary = [s1, s2, s3, s4]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
        events = (try? c.decode([ExtractedEvent].self, forKey: .events)) ?? []
        people = (try? c.decode([ExtractedPersonFact].self, forKey: .people)) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(overallSummary, forKey: .overallSummary)
        try c.encode(events, forKey: .events)
        try c.encode(people, forKey: .people)
    }
}
