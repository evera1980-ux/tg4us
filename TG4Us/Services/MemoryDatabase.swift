import Foundation
import GRDB

final class MemoryDatabase {
    static let shared = MemoryDatabase()

    private let dbQueue: DatabaseQueue

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        let dbURL = docs.appendingPathComponent("tg4us_memory.sqlite")
        do {
            let queue = try DatabaseQueue(path: dbURL.path)
            try Self.makeMigrator().migrate(queue)
            self.dbQueue = queue
        } catch {
            AILogger.shared.log("ERROR", "[MemoryDatabase] Migration failed, recreating DB: \(error)")
            print("[MemoryDatabase] Migration failed, recreating DB: \(error)")
            let backupURL = docs.appendingPathComponent("tg4us_memory.corrupt.\(Int(Foundation.Date().timeIntervalSince1970)).sqlite")
            try? FileManager.default.moveItem(at: dbURL, to: backupURL)
            UserDefaults.standard.removeObject(forKey: "tg4us.seed.murmur_2026_12_04.imported")
            do {
                let freshQueue = try DatabaseQueue(path: dbURL.path)
                try Self.makeMigrator().migrate(freshQueue)
                self.dbQueue = freshQueue
            } catch {
                fatalError("Failed to initialize fresh MemoryDatabase: \(error)")
            }
        }
    }

    private static func makeMigrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1_core_memory_schema") { db in
            try db.create(table: "events") { t in
                t.column("event_id", .text).primaryKey()
                t.column("primary_chat_id", .integer).notNull().indexed()
                t.column("primary_chat_title", .text).notNull()
                t.column("title", .text).notNull()
                t.column("status", .text).notNull().indexed()
                t.column("summary", .text).notNull()
                t.column("due_date", .text)
                t.column("embedding", .blob)
                t.column("created_at", .datetime).notNull()
                t.column("updated_at", .datetime).notNull()
            }

            try db.create(table: "event_timeline") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("event_id", .text).notNull().indexed()
                    .references("events", onDelete: .cascade)
                t.column("chat_id", .integer).notNull()
                t.column("source_msg_id", .integer).notNull()
                t.column("actor_user_id", .integer)
                t.column("actor_name", .text).notNull()
                t.column("action_note", .text).notNull()
                t.column("occurred_at", .datetime).notNull()
            }

            try db.create(table: "people") { t in
                t.column("user_id", .integer).primaryKey()
                t.column("display_name", .text).notNull()
                t.column("username", .text)
                t.column("role_tags", .text).notNull().defaults(to: "")
                t.column("traits_summary", .text).notNull().defaults(to: "")
                t.column("last_active_at", .datetime).notNull()
            }

            try db.create(table: "event_participants") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("event_id", .text).notNull().indexed()
                    .references("events", onDelete: .cascade)
                t.column("user_id", .integer).notNull().indexed()
                    .references("people", onDelete: .cascade)
                t.column("role", .text).notNull()
                t.column("commitment", .text).notNull()
                t.column("promised_due_date", .text)
                t.column("outcome", .text).notNull()
                t.uniqueKey(["event_id", "user_id"])
            }

            try db.create(table: "sync_watermarks") { t in
                t.column("chat_id", .integer).primaryKey()
                t.column("chat_title", .text).notNull()
                t.column("is_enabled", .boolean).notNull().defaults(to: false)
                t.column("last_processed_msg_id", .integer).notNull().defaults(to: 0)
                t.column("last_synced_at", .datetime)
            }

            // FTS5 virtual table for fast keyword recall across events
            try db.create(virtualTable: "events_fts", using: FTS5()) { t in
                t.synchronize(withTable: "events")
                t.column("title")
                t.column("summary")
                t.column("primary_chat_title")
            }
        }

        migrator.registerMigration("v2_watermark_date") { db in
            let cols = try db.columns(in: "sync_watermarks").map(\.name)
            if !cols.contains("last_processed_date") {
                try db.alter(table: "sync_watermarks") { t in
                    t.add(column: "last_processed_date", .datetime)
                }
            }
        }

        migrator.registerMigration("v3_auto_sync_flag") { db in
            let cols = try db.columns(in: "sync_watermarks").map(\.name)
            if !cols.contains("auto_sync_enabled") {
                try db.alter(table: "sync_watermarks") { t in
                    t.add(column: "auto_sync_enabled", .boolean).notNull().defaults(to: false)
                }
            }
        }

        migrator.registerMigration("v4_external_ref") { db in
            let cols = try db.columns(in: "events").map(\.name)
            if !cols.contains("external_ref") {
                try db.alter(table: "events") { t in
                    t.add(column: "external_ref", .text).indexed()
                }
            }
        }

        migrator.registerMigration("v5_cleanup_empty_events") { db in
            try db.execute(sql: "DELETE FROM events WHERE (title = '未命名事件' OR trim(title) = '') AND trim(summary) = ''")
        }

        migrator.registerMigration("v6_message_translations") { db in
            try db.create(table: "message_translations", ifNotExists: true) { t in
                t.column("chat_id", .integer).notNull()
                t.column("message_id", .integer).notNull()
                t.column("target_language", .text).notNull()
                t.column("translated_text", .text).notNull()
                t.column("created_at", .datetime).notNull()
                t.primaryKey(["chat_id", "message_id", "target_language"])
            }
        }

        migrator.registerMigration("v7_assistant_qa_history") { db in
            try db.create(table: "assistant_qa_history", ifNotExists: true) { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("chat_id", .integer)
                t.column("chat_title", .text).notNull().defaults(to: "")
                t.column("question", .text).notNull()
                t.column("answer", .text).notNull()
                t.column("created_at", .datetime).notNull()
            }
            try db.create(
                index: "idx_assistant_qa_chat_date",
                on: "assistant_qa_history",
                columns: ["chat_id", "created_at"],
                ifNotExists: true
            )
        }

        migrator.registerMigration("v8_chat_summaries") { db in
            try db.create(table: "chat_summaries", ifNotExists: true) { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("chat_id", .integer).notNull()
                t.column("chat_title", .text).notNull()
                t.column("scope_label", .text).notNull()
                t.column("result_json", .text).notNull()
                t.column("created_at", .datetime).notNull()
            }
            try db.create(
                index: "idx_chat_summaries_chat_date",
                on: "chat_summaries",
                columns: ["chat_id", "created_at"],
                ifNotExists: true
            )
        }

        return migrator
    }

    // MARK: - Whitelist & Watermarks

    func isChatEnabled(chatId: Int64) throws -> Bool {
        try dbQueue.read { db in
            let row = try SyncWatermarkRecord.fetchOne(db, key: chatId)
            return row?.isEnabled ?? false
        }
    }

    func setChatEnabled(chatId: Int64, chatTitle: String, enabled: Bool) throws {
        try dbQueue.write { db in
            if var existing = try SyncWatermarkRecord.fetchOne(db, key: chatId) {
                existing.chatTitle = chatTitle
                existing.isEnabled = enabled
                try existing.update(db)
            } else {
                let record = SyncWatermarkRecord(
                    chatId: chatId,
                    chatTitle: chatTitle,
                    isEnabled: enabled,
                    autoSyncEnabled: false,
                    lastProcessedMsgId: 0,
                    lastProcessedDate: nil,
                    lastSyncedAt: nil
                )
                try record.insert(db)
            }
        }
    }

    func setAutoSyncEnabled(chatId: Int64, chatTitle: String, enabled: Bool) throws {
        try dbQueue.write { db in
            if var existing = try SyncWatermarkRecord.fetchOne(db, key: chatId) {
                existing.chatTitle = chatTitle
                existing.autoSyncEnabled = enabled
                if enabled { existing.isEnabled = true }
                try existing.update(db)
            } else {
                let record = SyncWatermarkRecord(
                    chatId: chatId,
                    chatTitle: chatTitle,
                    isEnabled: enabled,
                    autoSyncEnabled: enabled,
                    lastProcessedMsgId: 0,
                    lastProcessedDate: nil,
                    lastSyncedAt: nil
                )
                try record.insert(db)
            }
        }
    }

    func fetchAutoSyncChatIds() throws -> Set<Int64> {
        try dbQueue.read { db in
            let rows = try SyncWatermarkRecord
                .filter(Column("auto_sync_enabled") == true)
                .fetchAll(db)
            return Set(rows.map(\.chatId))
        }
    }

    func fetchEnabledChatIds() throws -> Set<Int64> {
        try dbQueue.read { db in
            let rows = try SyncWatermarkRecord
                .filter(Column("is_enabled") == true)
                .fetchAll(db)
            return Set(rows.map(\.chatId))
        }
    }

    func fetchWatermark(chatId: Int64, chatTitle: String? = nil) throws -> SyncWatermarkRecord? {
        try dbQueue.read { db in
            if let exact = try SyncWatermarkRecord.fetchOne(db, key: chatId) {
                return exact
            }
            if let title = chatTitle {
                return try SyncWatermarkRecord
                    .filter(Column("chat_title") == title)
                    .fetchOne(db)
            }
            return nil
        }
    }

    func bindSeedWatermarkIfNeeded(chatId: Int64, chatTitle: String) throws {
        try dbQueue.write { db in
            if try SyncWatermarkRecord.fetchOne(db, key: chatId) != nil { return }
            if var placeholder = try SyncWatermarkRecord
                .filter(Column("chat_id") == 0 && Column("chat_title") == chatTitle)
                .fetchOne(db) {
                try db.execute(sql: "DELETE FROM sync_watermarks WHERE chat_id = 0 AND chat_title = ?", arguments: [chatTitle])
                placeholder.chatId = chatId
                try placeholder.insert(db)
                try db.execute(
                    sql: "UPDATE events SET primary_chat_id = ? WHERE primary_chat_id = 0 AND primary_chat_title = ?",
                    arguments: [chatId, chatTitle]
                )
            }
        }
    }

    func advanceWatermark(chatId: Int64, chatTitle: String, maxMsgId: Int64, maxMsgDate: Foundation.Date? = nil) throws {
        try dbQueue.write { db in
            let now = Foundation.Date()
            if var existing = try SyncWatermarkRecord.fetchOne(db, key: chatId) {
                existing.chatTitle = chatTitle
                if maxMsgId > existing.lastProcessedMsgId {
                    existing.lastProcessedMsgId = maxMsgId
                }
                if let maxMsgDate {
                    if let prevDate = existing.lastProcessedDate {
                        existing.lastProcessedDate = max(prevDate, maxMsgDate)
                    } else {
                        existing.lastProcessedDate = maxMsgDate
                    }
                }
                existing.lastSyncedAt = now
                try existing.update(db)
            } else {
                let record = SyncWatermarkRecord(
                    chatId: chatId,
                    chatTitle: chatTitle,
                    isEnabled: true,
                    autoSyncEnabled: false,
                    lastProcessedMsgId: maxMsgId,
                    lastProcessedDate: maxMsgDate,
                    lastSyncedAt: now
                )
                try record.insert(db)
            }
        }
    }

    // MARK: - Events & People Queries

    func fetchActiveEvents(limit: Int = 25) throws -> [EventRecord] {
        try dbQueue.read { db in
            try EventRecord
                .filter([
                    MemoryEventStatus.open.rawValue,
                    MemoryEventStatus.inProgress.rawValue,
                    MemoryEventStatus.blocked.rawValue
                ].contains(Column("status")))
                .order(Column("updated_at").desc)
                .limit(limit)
                .fetchAll(db)
        }
    }

    func fetchEvent(byExternalRef ref: String) throws -> EventRecord? {
        try dbQueue.read { db in
            try EventRecord
                .filter(Column("external_ref") == ref)
                .fetchOne(db)
        }
    }

    /// Upserts a structured event parsed directly from a PM bot (e.g. Murmur PM I-xxx).
    /// Returns true if created, false if updated (or skipped if unchanged).
    @discardableResult
    func upsertBotEvent(
        externalRef: String,
        chatId: Int64,
        chatTitle: String,
        title: String,
        status: MemoryEventStatus,
        summary: String,
        dueDate: String?,
        sourceMsgId: Int64,
        actorUserId: Int64,
        actorName: String,
        occurredAt: Foundation.Date
    ) throws -> (created: Bool, updated: Bool) {
        try dbQueue.write { db in
            if var existing = try EventRecord.filter(Column("external_ref") == externalRef).fetchOne(db) {
                let statusChanged = existing.status != status
                let summaryChanged = existing.summary != summary && !summary.isEmpty
                let dueChanged = (dueDate != nil && existing.dueDate != dueDate)

                guard statusChanged || summaryChanged || dueChanged else {
                    return (false, false)
                }

                existing.status = status
                if summaryChanged {
                    existing.summary = summary
                }
                if let dueDate, !dueDate.isEmpty {
                    existing.dueDate = dueDate
                }
                existing.updatedAt = occurredAt
                try existing.update(db)

                var timeline = EventTimelineRecord(
                    id: nil,
                    eventId: existing.eventId,
                    chatId: chatId,
                    sourceMsgId: sourceMsgId,
                    actorUserId: actorUserId,
                    actorName: actorName,
                    actionNote: "[\(externalRef)] 状态更新为 \(status.displayLabel)：\(summary)",
                    occurredAt: occurredAt
                )
                try timeline.insert(db)
                return (false, true)
            } else {
                let newId = UUID().uuidString
                let event = EventRecord(
                    eventId: newId,
                    externalRef: externalRef,
                    primaryChatId: chatId,
                    primaryChatTitle: chatTitle,
                    title: title,
                    status: status,
                    summary: summary,
                    dueDate: dueDate,
                    embedding: nil,
                    createdAt: occurredAt,
                    updatedAt: occurredAt
                )
                try event.insert(db)

                var timeline = EventTimelineRecord(
                    id: nil,
                    eventId: newId,
                    chatId: chatId,
                    sourceMsgId: sourceMsgId,
                    actorUserId: actorUserId,
                    actorName: actorName,
                    actionNote: "[\(externalRef)] PM Bot 建档：\(summary)",
                    occurredAt: occurredAt
                )
                try timeline.insert(db)
                return (true, false)
            }
        }
    }

    func fetchEvents(forChatId chatId: Int64, chatTitle: String, limit: Int = 25) throws -> [EventRecord] {
        try dbQueue.read { db in
            try EventRecord
                .filter(Column("primary_chat_id") == chatId || Column("primary_chat_title") == chatTitle)
                .order(Column("updated_at").desc)
                .limit(limit)
                .fetchAll(db)
        }
    }

    func fetchAllPeople(limit: Int = 30) throws -> [PersonRecord] {
        try dbQueue.read { db in
            try PersonRecord
                .order(Column("last_active_at").desc)
                .limit(limit)
                .fetchAll(db)
        }
    }

    func fetchEvents(statusFilter: MemoryEventStatus? = nil) throws -> [EventRecord] {
        try dbQueue.read { db in
            var request = EventRecord.order(Column("updated_at").desc)
            if let statusFilter {
                request = request.filter(Column("status") == statusFilter.rawValue)
            }
            return try request.fetchAll(db)
        }
    }

    func fetchEventDetail(eventId: String) throws -> EventDetail? {
        try dbQueue.read { db in
            guard let event = try EventRecord.fetchOne(db, key: eventId) else { return nil }
            let timeline = try EventTimelineRecord
                .filter(Column("event_id") == eventId)
                .order(Column("occurred_at").asc)
                .fetchAll(db)
            let participants = try EventParticipantRecord
                .filter(Column("event_id") == eventId)
                .fetchAll(db)

            var joined: [(EventParticipantRecord, PersonRecord?)] = []
            for p in participants {
                let person = try PersonRecord.fetchOne(db, key: p.userId)
                joined.append((p, person))
            }
            return EventDetail(event: event, timeline: timeline, participants: joined)
        }
    }

    func fetchPeopleWithStats(forChatId chatId: Int64? = nil, chatTitle: String? = nil) throws -> [PersonWorkloadSummary] {
        try dbQueue.read { db in
            let people = try PersonRecord.order(Column("last_active_at").desc).fetchAll(db)
            var summaries: [PersonWorkloadSummary] = []

            for person in people {
                let participations = try EventParticipantRecord
                    .filter(Column("user_id") == person.userId)
                    .fetchAll(db)

                var activeCount = 0
                var completedCount = 0
                var delayedCount = 0
                var commitments: [(String, ParticipantRole, String, CommitmentOutcome)] = []

                for p in participations {
                    guard let event = try EventRecord.fetchOne(db, key: p.eventId) else { continue }
                    if let chatId, let chatTitle {
                        let matchesChat = (event.primaryChatId == chatId || event.primaryChatTitle == chatTitle)
                        if !matchesChat { continue }
                    }

                    if p.outcome == .pending { activeCount += 1 }
                    if p.outcome == .completedOnTime { completedCount += 1 }
                    if p.outcome == .delayed { delayedCount += 1 }
                    commitments.append((event.title, p.role, p.commitment, p.outcome))
                }

                if chatId != nil && commitments.isEmpty {
                    continue
                }

                summaries.append(PersonWorkloadSummary(
                    person: person,
                    activeTaskCount: activeCount,
                    completedTaskCount: completedCount,
                    delayedTaskCount: delayedCount,
                    recentCommitments: commitments
                ))
            }
            return summaries
        }
    }

    func fetchAllPeopleWithStats() throws -> [PersonWorkloadSummary] {
        try fetchPeopleWithStats(forChatId: nil, chatTitle: nil)
    }

    // MARK: - Transactional Writes

    func upsertPerson(_ person: PersonRecord) throws {
        try dbQueue.write { db in
            if var existing = try PersonRecord.fetchOne(db, key: person.userId) {
                existing.displayName = person.displayName
                if let username = person.username, !username.isEmpty {
                    existing.username = username
                }
                if !person.roleTags.isEmpty {
                    existing.roleTags = person.roleTags
                }
                if !person.traitsSummary.isEmpty {
                    existing.traitsSummary = person.traitsSummary
                }
                existing.lastActiveAt = max(existing.lastActiveAt, person.lastActiveAt)
                try existing.update(db)
            } else {
                try person.insert(db)
            }
        }
    }

    func saveNewEvent(
        event: EventRecord,
        timelineEntry: EventTimelineRecord,
        participants: [EventParticipantRecord]
    ) throws {
        try dbQueue.write { db in
            try event.insert(db)
            var timeline = timelineEntry
            try timeline.insert(db)

            for var p in participants {
                // Ensure person exists before foreign key insert
                if try PersonRecord.fetchOne(db, key: p.userId) == nil {
                    let stub = PersonRecord(
                        userId: p.userId,
                        displayName: "User \(p.userId)",
                        username: nil,
                        roleTags: "",
                        traitsSummary: "",
                        lastActiveAt: event.updatedAt
                    )
                    try stub.insert(db)
                }
                try p.insert(db, onConflict: .replace)
            }
        }
    }

    func updateExistingEvent(
        eventId: String,
        newStatus: MemoryEventStatus,
        newSummary: String,
        newDueDate: String?,
        newEmbedding: Data?,
        timelineEntry: EventTimelineRecord,
        participants: [EventParticipantRecord]
    ) throws {
        try dbQueue.write { db in
            guard var event = try EventRecord.fetchOne(db, key: eventId) else { return }
            event.status = newStatus
            event.summary = newSummary
            if let newDueDate, !newDueDate.isEmpty {
                event.dueDate = newDueDate
            }
            if let newEmbedding {
                event.embedding = newEmbedding
            }
            event.updatedAt = Foundation.Date()
            try event.update(db)

            var timeline = timelineEntry
            try timeline.insert(db)

            for var p in participants {
                if try PersonRecord.fetchOne(db, key: p.userId) == nil {
                    let stub = PersonRecord(
                        userId: p.userId,
                        displayName: "User \(p.userId)",
                        username: nil,
                        roleTags: "",
                        traitsSummary: "",
                        lastActiveAt: event.updatedAt
                    )
                    try stub.insert(db)
                }
                try p.insert(db, onConflict: .replace)
            }
        }
    }

    // MARK: - Hybrid Retrieval (FTS5 + Vector Similarity)

    func searchEventsFTS(query: String, limit: Int = 10) throws -> [EventRecord] {
        let tokens = query
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return [] }
        let ftsQuery = tokens.map { "\($0)*" }.joined(separator: " OR ")

        return try dbQueue.read { db in
            let sql = """
            SELECT events.*
            FROM events
            JOIN events_fts ON events_fts.rowid = events.rowid
            WHERE events_fts MATCH ?
            ORDER BY bm25(events_fts)
            LIMIT ?
            """
            return try EventRecord.fetchAll(db, sql: sql, arguments: [ftsQuery, limit])
        }
    }

    func fetchAllEventsWithEmbeddings() throws -> [EventRecord] {
        try dbQueue.read { db in
            try EventRecord
                .filter(Column("embedding") != nil)
                .fetchAll(db)
        }
    }

    func clearAllMemory() throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM event_timeline")
            try db.execute(sql: "DELETE FROM event_participants")
            try db.execute(sql: "DELETE FROM events")
            try db.execute(sql: "DELETE FROM people")
            try db.execute(sql: "DELETE FROM assistant_qa_history")
            try db.execute(sql: "UPDATE sync_watermarks SET last_processed_msg_id = 0, last_processed_date = NULL, last_synced_at = NULL")
        }
    }

    func insertSeedWatermark(_ watermark: SyncWatermarkRecord) throws {
        try dbQueue.write { db in
            if try SyncWatermarkRecord.fetchOne(db, key: watermark.chatId) == nil &&
               (try SyncWatermarkRecord.filter(Column("chat_title") == watermark.chatTitle).fetchOne(db) == nil) {
                try watermark.insert(db)
            }
        }
    }

    // MARK: - Message Translations Persistence

    func fetchTranslations(forChatId chatId: Int64, targetLanguage: String) throws -> [Int64: String] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT message_id, translated_text FROM message_translations WHERE chat_id = ? AND target_language = ?",
                arguments: [chatId, targetLanguage]
            )
            var result: [Int64: String] = [:]
            for row in rows {
                let msgId: Int64 = row["message_id"]
                let text: String = row["translated_text"]
                result[msgId] = text
            }
            return result
        }
    }

    func saveTranslation(chatId: Int64, messageId: Int64, targetLanguage: String, translatedText: String) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: """
                INSERT INTO message_translations (chat_id, message_id, target_language, translated_text, created_at)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(chat_id, message_id, target_language) DO UPDATE SET
                    translated_text = excluded.translated_text,
                    created_at = excluded.created_at
                """,
                arguments: [chatId, messageId, targetLanguage, translatedText, Foundation.Date()]
            )
        }
    }

    // MARK: - Assistant Q&A History

    func saveQARecord(chatId: Int64?, chatTitle: String, question: String, answer: String) throws -> AssistantQARecord {
        try dbQueue.write { db in
            var record = AssistantQARecord(
                id: nil,
                chatId: chatId,
                chatTitle: chatTitle,
                question: question,
                answer: answer,
                createdAt: Foundation.Date()
            )
            try record.insert(db)
            return record
        }
    }

    func fetchQAHistory(forChatId chatId: Int64? = nil, limit: Int = 50) throws -> [AssistantQARecord] {
        try dbQueue.read { db in
            var request = AssistantQARecord
                .order(Column("created_at").desc)
                .limit(limit)
            if let chatId {
                request = request.filter(Column("chat_id") == chatId)
            }
            return try request.fetchAll(db)
        }
    }

    func deleteQARecord(id: Int64) throws {
        try dbQueue.write { db in
            _ = try AssistantQARecord.deleteOne(db, key: id)
        }
    }

    func clearQAHistory(forChatId chatId: Int64? = nil) throws {
        try dbQueue.write { db in
            if let chatId {
                try db.execute(sql: "DELETE FROM assistant_qa_history WHERE chat_id = ?", arguments: [chatId])
            } else {
                try db.execute(sql: "DELETE FROM assistant_qa_history")
            }
        }
    }

    // MARK: - Chat Summaries Persistence

    func saveChatSummary(chatId: Int64, chatTitle: String, scopeLabel: String, result: ChatAnalysisResult) throws -> ChatSummaryRecord {
        let data = try JSONEncoder().encode(result)
        let json = String(data: data, encoding: .utf8) ?? "{}"
        return try dbQueue.write { db in
            var record = ChatSummaryRecord(
                id: nil,
                chatId: chatId,
                chatTitle: chatTitle,
                scopeLabel: scopeLabel,
                resultJson: json,
                createdAt: Foundation.Date()
            )
            try record.insert(db)
            return record
        }
    }

    func fetchChatSummaries(forChatId chatId: Int64, limit: Int = 20) throws -> [ChatSummaryRecord] {
        try dbQueue.read { db in
            try ChatSummaryRecord
                .filter(Column("chat_id") == chatId)
                .order(Column("created_at").desc)
                .limit(limit)
                .fetchAll(db)
        }
    }

    func deleteChatSummary(id: Int64) throws {
        try dbQueue.write { db in
            _ = try ChatSummaryRecord.deleteOne(db, key: id)
        }
    }

    func clearChatSummaries(forChatId chatId: Int64) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM chat_summaries WHERE chat_id = ?", arguments: [chatId])
        }
    }
}
