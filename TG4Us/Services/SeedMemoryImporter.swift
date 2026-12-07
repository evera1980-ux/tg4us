import Foundation

enum SeedMemoryImporter {
    private static let importedFlagKey = "tg4us.seed.murmur_2026_12_04.imported"

    private struct SeedBundle: Decodable {
        struct SeedWatermark: Decodable {
            let chatId: Int64
            let chatTitle: String
            let isEnabled: Bool
            let lastProcessedMsgId: Int64
            let lastProcessedDate: Foundation.Date

            enum CodingKeys: String, CodingKey {
                case chatId = "chat_id"
                case chatTitle = "chat_title"
                case isEnabled = "is_enabled"
                case lastProcessedMsgId = "last_processed_msg_id"
                case lastProcessedDate = "last_processed_date"
            }
        }

        struct SeedPerson: Decodable {
            let userId: Int64
            let displayName: String
            let username: String?
            let roleTags: String
            let traitsSummary: String
            let lastActiveAt: Foundation.Date

            enum CodingKeys: String, CodingKey {
                case userId = "user_id"
                case displayName = "display_name"
                case username
                case roleTags = "role_tags"
                case traitsSummary = "traits_summary"
                case lastActiveAt = "last_active_at"
            }
        }

        struct SeedTimeline: Decodable {
            let sourceMsgId: Int64
            let actorUserId: Int64?
            let actorName: String
            let actionNote: String
            let occurredAt: Foundation.Date

            enum CodingKeys: String, CodingKey {
                case sourceMsgId = "source_msg_id"
                case actorUserId = "actor_user_id"
                case actorName = "actor_name"
                case actionNote = "action_note"
                case occurredAt = "occurred_at"
            }
        }

        struct SeedParticipant: Decodable {
            let userId: Int64
            let role: ParticipantRole
            let commitment: String
            let promisedDueDate: String?
            let outcome: CommitmentOutcome

            enum CodingKeys: String, CodingKey {
                case userId = "user_id"
                case role
                case commitment
                case promisedDueDate = "promised_due_date"
                case outcome
            }
        }

        struct SeedEvent: Decodable {
            let eventId: String
            let title: String
            let status: MemoryEventStatus
            let summary: String
            let dueDate: String?
            let createdAt: Foundation.Date
            let updatedAt: Foundation.Date
            let timeline: [SeedTimeline]
            let participants: [SeedParticipant]

            enum CodingKeys: String, CodingKey {
                case eventId = "event_id"
                case title
                case status
                case summary
                case dueDate = "due_date"
                case createdAt = "created_at"
                case updatedAt = "updated_at"
                case timeline
                case participants
            }
        }

        let seedVersion: String
        let watermark: SeedWatermark
        let people: [SeedPerson]
        let events: [SeedEvent]

        enum CodingKeys: String, CodingKey {
            case seedVersion = "seed_version"
            case watermark
            case people
            case events
        }
    }

    static func importIfNeeded(into db: MemoryDatabase = .shared) {
        if UserDefaults.standard.bool(forKey: importedFlagKey) {
            return
        }

        guard let url = Bundle.main.url(forResource: "murmur_seed_memory", withExtension: "json"),
              let data = try? Data(contentsOf: url) else {
            AILogger.shared.log("WARN", "[SeedImport] murmur_seed_memory.json not found in bundle")
            return
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        do {
            let seed = try decoder.decode(SeedBundle.self, from: data)

            for p in seed.people {
                let record = PersonRecord(
                    userId: p.userId,
                    displayName: p.displayName,
                    username: p.username,
                    roleTags: p.roleTags,
                    traitsSummary: p.traitsSummary,
                    lastActiveAt: p.lastActiveAt
                )
                try db.upsertPerson(record)
            }

            for ev in seed.events {
                if (try? db.fetchEventDetail(eventId: ev.eventId)) != nil {
                    continue
                }
                let eventRecord = EventRecord(
                    eventId: ev.eventId,
                    externalRef: nil,
                    primaryChatId: seed.watermark.chatId,
                    primaryChatTitle: seed.watermark.chatTitle,
                    title: ev.title,
                    status: ev.status,
                    summary: ev.summary,
                    dueDate: ev.dueDate,
                    embedding: nil,
                    createdAt: ev.createdAt,
                    updatedAt: ev.updatedAt
                )

                guard let firstNode = ev.timeline.first else { continue }
                let firstTimeline = EventTimelineRecord(
                    id: nil,
                    eventId: ev.eventId,
                    chatId: seed.watermark.chatId,
                    sourceMsgId: firstNode.sourceMsgId,
                    actorUserId: firstNode.actorUserId,
                    actorName: firstNode.actorName,
                    actionNote: firstNode.actionNote,
                    occurredAt: firstNode.occurredAt
                )
                let participants = ev.participants.map { spec in
                    EventParticipantRecord(
                        id: nil,
                        eventId: ev.eventId,
                        userId: spec.userId,
                        role: spec.role,
                        commitment: spec.commitment,
                        promisedDueDate: spec.promisedDueDate,
                        outcome: spec.outcome
                    )
                }

                try db.saveNewEvent(
                    event: eventRecord,
                    timelineEntry: firstTimeline,
                    participants: participants
                )

                for extraNode in ev.timeline.dropFirst() {
                    let extraTimeline = EventTimelineRecord(
                        id: nil,
                        eventId: ev.eventId,
                        chatId: seed.watermark.chatId,
                        sourceMsgId: extraNode.sourceMsgId,
                        actorUserId: extraNode.actorUserId,
                        actorName: extraNode.actorName,
                        actionNote: extraNode.actionNote,
                        occurredAt: extraNode.occurredAt
                    )
                    try db.updateExistingEvent(
                        eventId: ev.eventId,
                        newStatus: ev.status,
                        newSummary: ev.summary,
                        newDueDate: ev.dueDate,
                        newEmbedding: nil,
                        timelineEntry: extraTimeline,
                        participants: []
                    )
                }
            }

            let watermarkRecord = SyncWatermarkRecord(
                chatId: seed.watermark.chatId,
                chatTitle: seed.watermark.chatTitle,
                isEnabled: seed.watermark.isEnabled,
                autoSyncEnabled: false,
                lastProcessedMsgId: seed.watermark.lastProcessedMsgId,
                lastProcessedDate: seed.watermark.lastProcessedDate,
                lastSyncedAt: Foundation.Date()
            )
            try db.insertSeedWatermark(watermarkRecord)

            UserDefaults.standard.set(true, forKey: importedFlagKey)
            AILogger.shared.log("INFO", "[SeedImport] Imported seed=\(seed.seedVersion) people=\(seed.people.count) events=\(seed.events.count)")
        } catch {
            AILogger.shared.log("ERROR", "[SeedImport] Failed: \(error.localizedDescription)")
        }
    }
}
