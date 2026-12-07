import Foundation
import GRDB

enum MemoryEventStatus: String, Codable, CaseIterable, DatabaseValueConvertible {
    case open
    case inProgress = "in_progress"
    case blocked
    case resolved
    case archived

    var displayLabel: String {
        switch self {
        case .open: return "待处理"
        case .inProgress: return "进行中"
        case .blocked: return "已阻塞"
        case .resolved: return "已解决"
        case .archived: return "已归档"
        }
    }
}

enum ParticipantRole: String, Codable, CaseIterable, DatabaseValueConvertible {
    case owner
    case collaborator
    case requester
    case blocker

    var displayLabel: String {
        switch self {
        case .owner: return "负责人"
        case .collaborator: return "协作者"
        case .requester: return "发起人"
        case .blocker: return "卡点方"
        }
    }
}

enum CommitmentOutcome: String, Codable, CaseIterable, DatabaseValueConvertible {
    case pending
    case completedOnTime = "completed_on_time"
    case delayed
    case dropped

    var displayLabel: String {
        switch self {
        case .pending: return "进行中"
        case .completedOnTime: return "按时完成"
        case .delayed: return "延期"
        case .dropped: return "搁置/取消"
        }
    }
}

struct EventRecord: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "events"

    var id: String { eventId }
    var eventId: String
    var externalRef: String?
    var primaryChatId: Int64
    var primaryChatTitle: String
    var title: String
    var status: MemoryEventStatus
    var summary: String
    var dueDate: String?
    var embedding: Data?
    var createdAt: Foundation.Date
    var updatedAt: Foundation.Date

    enum CodingKeys: String, CodingKey {
        case eventId = "event_id"
        case externalRef = "external_ref"
        case primaryChatId = "primary_chat_id"
        case primaryChatTitle = "primary_chat_title"
        case title
        case status
        case summary
        case dueDate = "due_date"
        case embedding
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

struct EventTimelineRecord: Codable, FetchableRecord, MutablePersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "event_timeline"

    var id: Int64?
    var eventId: String
    var chatId: Int64
    var sourceMsgId: Int64
    var actorUserId: Int64?
    var actorName: String
    var actionNote: String
    var occurredAt: Foundation.Date

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    enum CodingKeys: String, CodingKey {
        case id
        case eventId = "event_id"
        case chatId = "chat_id"
        case sourceMsgId = "source_msg_id"
        case actorUserId = "actor_user_id"
        case actorName = "actor_name"
        case actionNote = "action_note"
        case occurredAt = "occurred_at"
    }
}

struct PersonRecord: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "people"

    var id: Int64 { userId }
    var userId: Int64
    var displayName: String
    var username: String?
    var roleTags: String
    var traitsSummary: String
    var lastActiveAt: Foundation.Date

    enum CodingKeys: String, CodingKey {
        case userId = "user_id"
        case displayName = "display_name"
        case username
        case roleTags = "role_tags"
        case traitsSummary = "traits_summary"
        case lastActiveAt = "last_active_at"
    }
}

struct EventParticipantRecord: Codable, FetchableRecord, MutablePersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "event_participants"

    var id: Int64?
    var eventId: String
    var userId: Int64
    var role: ParticipantRole
    var commitment: String
    var promisedDueDate: String?
    var outcome: CommitmentOutcome

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    enum CodingKeys: String, CodingKey {
        case id
        case eventId = "event_id"
        case userId = "user_id"
        case role
        case commitment
        case promisedDueDate = "promised_due_date"
        case outcome
    }
}

struct SyncWatermarkRecord: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "sync_watermarks"

    var id: Int64 { chatId }
    var chatId: Int64
    var chatTitle: String
    var isEnabled: Bool
    var autoSyncEnabled: Bool
    var lastProcessedMsgId: Int64
    var lastProcessedDate: Foundation.Date?
    var lastSyncedAt: Foundation.Date?

    enum CodingKeys: String, CodingKey {
        case chatId = "chat_id"
        case chatTitle = "chat_title"
        case isEnabled = "is_enabled"
        case autoSyncEnabled = "auto_sync_enabled"
        case lastProcessedMsgId = "last_processed_msg_id"
        case lastProcessedDate = "last_processed_date"
        case lastSyncedAt = "last_synced_at"
    }
}

struct EventDetail: Equatable {
    let event: EventRecord
    let timeline: [EventTimelineRecord]
    let participants: [(participant: EventParticipantRecord, person: PersonRecord?)]

    static func == (lhs: EventDetail, rhs: EventDetail) -> Bool {
        lhs.event == rhs.event && lhs.timeline == rhs.timeline
    }
}

struct PersonWorkloadSummary: Identifiable, Equatable {
    var id: Int64 { person.userId }
    let person: PersonRecord
    let activeTaskCount: Int
    let completedTaskCount: Int
    let delayedTaskCount: Int
    let recentCommitments: [(eventTitle: String, role: ParticipantRole, commitment: String, outcome: CommitmentOutcome)]

    static func == (lhs: PersonWorkloadSummary, rhs: PersonWorkloadSummary) -> Bool {
        lhs.person == rhs.person &&
        lhs.activeTaskCount == rhs.activeTaskCount &&
        lhs.completedTaskCount == rhs.completedTaskCount &&
        lhs.delayedTaskCount == rhs.delayedTaskCount
    }
}

struct AssistantQARecord: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "assistant_qa_history"

    var id: Int64?
    var chatId: Int64?
    var chatTitle: String
    var question: String
    var answer: String
    var createdAt: Foundation.Date

    enum CodingKeys: String, CodingKey {
        case id
        case chatId = "chat_id"
        case chatTitle = "chat_title"
        case question
        case answer
        case createdAt = "created_at"
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

struct ChatSummaryRecord: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "chat_summaries"

    var id: Int64?
    var chatId: Int64
    var chatTitle: String
    var scopeLabel: String
    var resultJson: String
    var createdAt: Foundation.Date

    enum CodingKeys: String, CodingKey {
        case id
        case chatId = "chat_id"
        case chatTitle = "chat_title"
        case scopeLabel = "scope_label"
        case resultJson = "result_json"
        case createdAt = "created_at"
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    func decodedResult() -> ChatAnalysisResult? {
        guard let data = resultJson.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ChatAnalysisResult.self, from: data)
    }
}
