import Foundation

@MainActor
final class MemoryService: ObservableObject {
    @Published var events: [EventRecord] = []
    @Published var people: [PersonWorkloadSummary] = []
    @Published var qaHistory: [AssistantQARecord] = []
    @Published var enabledChatIds: Set<Int64> = []
    @Published var autoSyncChatIds: Set<Int64> = []
    @Published var isSyncing = false
    @Published var isPaused = false
    @Published var isAnswering = false
    @Published var currentSyncChatTitle: String?
    @Published var currentChunkIndex = 0
    @Published var totalChunksCount = 0
    @Published var lastSyncCreatedCount = 0
    @Published var lastSyncUpdatedCount = 0
    @Published var currentWatermarkMsgId: Int64 = 0
    @Published var syncProgressText: String?
    @Published var lastStatusMessage: String?
    @Published var activeModelBanner: ModelCallBanner?

    private enum SyncSettingKeys {
        static let batchMessageCount = "tg4us.memory.batchMessageCount"
        static let maxContextChars = "tg4us.memory.maxContextChars"
        static let requestDelaySeconds = "tg4us.memory.requestDelaySeconds"
    }

    @Published var batchMessageCount: Int {
        didSet { UserDefaults.standard.set(batchMessageCount, forKey: SyncSettingKeys.batchMessageCount) }
    }
    @Published var maxContextChars: Int {
        didSet { UserDefaults.standard.set(maxContextChars, forKey: SyncSettingKeys.maxContextChars) }
    }
    @Published var requestDelaySeconds: Double {
        didSet { UserDefaults.standard.set(requestDelaySeconds, forKey: SyncSettingKeys.requestDelaySeconds) }
    }

    private var isCancelRequested = false
    private var autoSyncDebounceTasks: [Int64: Task<Void, Never>] = [:]
    private let db = MemoryDatabase.shared
    private let router = SmartAIRouter()
    private let logger = AILogger.shared

    init() {
        let savedBatch = UserDefaults.standard.integer(forKey: SyncSettingKeys.batchMessageCount)
        self.batchMessageCount = savedBatch > 0 ? savedBatch : 50

        let savedChars = UserDefaults.standard.integer(forKey: SyncSettingKeys.maxContextChars)
        self.maxContextChars = savedChars > 0 ? savedChars : 12_000

        if UserDefaults.standard.object(forKey: SyncSettingKeys.requestDelaySeconds) != nil {
            self.requestDelaySeconds = UserDefaults.standard.double(forKey: SyncSettingKeys.requestDelaySeconds)
        } else {
            self.requestDelaySeconds = 1.0
        }

        SeedMemoryImporter.importIfNeeded(into: db)
        reloadAll()
    }

    func resetAdvancedSyncSettings() {
        batchMessageCount = 50
        maxContextChars = 12_000
        requestDelaySeconds = 1.0
    }

    func reloadAll() {
        do {
            events = try db.fetchEvents()
            people = try db.fetchAllPeopleWithStats()
            qaHistory = try db.fetchQAHistory(limit: 100)
            enabledChatIds = try db.fetchEnabledChatIds()
            autoSyncChatIds = try db.fetchAutoSyncChatIds()
        } catch {
            lastStatusMessage = "Memory load error: \(error.localizedDescription)"
        }
    }

    func toggleChatMemory(chatId: Int64, chatTitle: String) {
        let currentlyEnabled = enabledChatIds.contains(chatId)
        do {
            try db.setChatEnabled(chatId: chatId, chatTitle: chatTitle, enabled: !currentlyEnabled)
            reloadAll()
        } catch {
            lastStatusMessage = "Toggle error: \(error.localizedDescription)"
        }
    }

    func toggleAutoSync(chatId: Int64, chatTitle: String) {
        let currentlyAuto = autoSyncChatIds.contains(chatId)
        do {
            try db.setAutoSyncEnabled(chatId: chatId, chatTitle: chatTitle, enabled: !currentlyAuto)
            reloadAll()
            logger.log("INFO", "[AutoSync] chat=\(chatTitle)(\(chatId)) set autoSync=\(!currentlyAuto)")
        } catch {
            lastStatusMessage = "Auto-sync toggle error: \(error.localizedDescription)"
        }
    }

    func scheduleAutoSyncIfEnabled(
        chatId: Int64,
        chatTitle: String,
        messages: [MessageItem],
        config: AIConfig,
        fileURLResolver: ((Int) -> URL?)? = nil
    ) {
        try? db.bindSeedWatermarkIfNeeded(chatId: chatId, chatTitle: chatTitle)
        let currentAutoIds = (try? db.fetchAutoSyncChatIds()) ?? autoSyncChatIds
        if currentAutoIds != autoSyncChatIds {
            autoSyncChatIds = currentAutoIds
        }
        guard currentAutoIds.contains(chatId) else { return }

        autoSyncDebounceTasks[chatId]?.cancel()
        autoSyncDebounceTasks[chatId] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000) // 3s debounce for burst messages
            guard !Task.isCancelled, let self else { return }
            await self.syncChatMemory(
                chatId: chatId,
                chatTitle: chatTitle,
                messages: messages,
                config: config,
                options: AIExecutionOptions(),
                isSilent: true,
                fileURLResolver: fileURLResolver
            )
        }
    }

    func eventsForChat(chatId: Int64, chatTitle: String) -> [EventRecord] {
        (try? db.fetchEvents(forChatId: chatId, chatTitle: chatTitle, limit: 100)) ?? []
    }

    func peopleForChat(chatId: Int64, chatTitle: String) -> [PersonWorkloadSummary] {
        (try? db.fetchPeopleWithStats(forChatId: chatId, chatTitle: chatTitle)) ?? []
    }

    func fetchDetail(for eventId: String) -> EventDetail? {
        try? db.fetchEventDetail(eventId: eventId)
    }

    func pauseSync() {
        guard isSyncing, !isPaused else { return }
        isPaused = true
        syncProgressText = "已暂停（当前已完成 \(currentChunkIndex)/\(totalChunksCount) 批，断点已保存）"
        logger.log("INFO", "[MemorySync] Paused by user at chunk \(currentChunkIndex)/\(totalChunksCount)")
    }

    func resumeSync() {
        guard isSyncing, isPaused else { return }
        isPaused = false
        logger.log("INFO", "[MemorySync] Resumed by user from chunk \(currentChunkIndex + 1)/\(totalChunksCount)")
    }

    func cancelSync() {
        guard isSyncing else { return }
        isCancelRequested = true
        isPaused = false
        syncProgressText = "正在停止（已完成批次已保存）..."
        logger.log("INFO", "[MemorySync] Cancel requested by user at chunk \(currentChunkIndex)/\(totalChunksCount)")
    }

    func clearAllMemory() {
        do {
            try db.clearAllMemory()
            reloadAll()
            lastStatusMessage = "已清空全部本地记忆。"
        } catch {
            lastStatusMessage = "清空失败: \(error.localizedDescription)"
        }
    }

    // MARK: - Incremental Ingestion & State Update

    nonisolated private static func decodeFlexInt64<K: CodingKey>(from c: KeyedDecodingContainer<K>, key: K) -> Int64? {
        if let val = try? c.decodeIfPresent(Int64.self, forKey: key) {
            return val
        }
        if let str = try? c.decodeIfPresent(String.self, forKey: key) {
            let digits = str.trimmingCharacters(in: .whitespacesAndNewlines)
            return Int64(digits)
        }
        return nil
    }

    private struct ExtractionPayload: Decodable {
        struct PersonAction: Decodable {
            let userId: Int64?
            let displayName: String
            let roleTags: String?
            let traitsNote: String?

            enum CodingKeys: String, CodingKey {
                case userId = "user_id"
                case displayName = "display_name"
                case roleTags = "role_tags"
                case traitsNote = "traits_note"
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                userId = MemoryService.decodeFlexInt64(from: c, key: .userId)
                displayName = (try? c.decodeIfPresent(String.self, forKey: .displayName)) ?? "成员"
                roleTags = try? c.decodeIfPresent(String.self, forKey: .roleTags)
                traitsNote = try? c.decodeIfPresent(String.self, forKey: .traitsNote)
            }
        }

        struct ParticipantSpec: Decodable {
            let userId: Int64?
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

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                userId = MemoryService.decodeFlexInt64(from: c, key: .userId)
                let rawRole = (try? c.decodeIfPresent(String.self, forKey: .role))?.lowercased() ?? ""
                role = ParticipantRole(rawValue: rawRole) ?? .collaborator
                commitment = (try? c.decodeIfPresent(String.self, forKey: .commitment)) ?? ""
                promisedDueDate = try? c.decodeIfPresent(String.self, forKey: .promisedDueDate)
                let rawOutcome = (try? c.decodeIfPresent(String.self, forKey: .outcome))?.lowercased() ?? ""
                outcome = CommitmentOutcome(rawValue: rawOutcome) ?? .pending
            }
        }

        struct EventAction: Decodable {
            let action: String
            let eventId: String?
            let title: String
            let status: MemoryEventStatus
            let summary: String
            let dueDate: String?
            let timelineNote: String
            let actorUserId: Int64?
            let actorName: String?
            let sourceMsgId: Int64?
            let participants: [ParticipantSpec]

            enum CodingKeys: String, CodingKey {
                case action
                case eventId = "event_id"
                case title
                case status
                case summary
                case dueDate = "due_date"
                case timelineNote = "timeline_note"
                case actorUserId = "actor_user_id"
                case actorName = "actor_name"
                case sourceMsgId = "source_msg_id"
                case participants
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                action = (try? c.decodeIfPresent(String.self, forKey: .action)) ?? "create"
                eventId = try? c.decodeIfPresent(String.self, forKey: .eventId)
                title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
                let rawStatus = (try? c.decodeIfPresent(String.self, forKey: .status))?.lowercased() ?? "open"
                switch rawStatus {
                case "in_progress", "inprogress", "doing", "active":
                    status = .inProgress
                case "blocked", "stuck":
                    status = .blocked
                case "resolved", "done", "completed", "closed":
                    status = .resolved
                case "archived":
                    status = .archived
                default:
                    status = .open
                }
                summary = (try? c.decodeIfPresent(String.self, forKey: .summary)) ?? ""
                dueDate = try? c.decodeIfPresent(String.self, forKey: .dueDate)
                timelineNote = (try? c.decodeIfPresent(String.self, forKey: .timelineNote)) ?? summary
                actorUserId = MemoryService.decodeFlexInt64(from: c, key: .actorUserId)
                actorName = try? c.decodeIfPresent(String.self, forKey: .actorName)
                sourceMsgId = MemoryService.decodeFlexInt64(from: c, key: .sourceMsgId)
                participants = (try? c.decodeIfPresent([ParticipantSpec].self, forKey: .participants)) ?? []
            }
        }

        let people: [PersonAction]
        let events: [EventAction]

        enum CodingKeys: String, CodingKey {
            case people
            case events
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            people = (try? c.decodeIfPresent([PersonAction].self, forKey: .people)) ?? []
            events = (try? c.decodeIfPresent([EventAction].self, forKey: .events)) ?? []
        }
    }

    func syncChatMemory(
        chatId: Int64,
        chatTitle: String,
        messages: [MessageItem],
        config: AIConfig,
        options: AIExecutionOptions = AIExecutionOptions(),
        isSilent: Bool = false,
        fileURLResolver: ((Int) -> URL?)? = nil
    ) async {
        guard !isSyncing else { return }
        isSyncing = true
        isPaused = false
        isCancelRequested = false
        currentSyncChatTitle = chatTitle
        currentChunkIndex = 0
        totalChunksCount = 0
        lastSyncCreatedCount = 0
        lastSyncUpdatedCount = 0
        if !isSilent {
            lastStatusMessage = nil
        }
        syncProgressText = nil
        defer {
            isSyncing = false
            isPaused = false
            isCancelRequested = false
            syncProgressText = nil
        }

        do {
            try db.bindSeedWatermarkIfNeeded(chatId: chatId, chatTitle: chatTitle)
            let watermarkRecord = try db.fetchWatermark(chatId: chatId, chatTitle: chatTitle)
            let watermark = watermarkRecord?.lastProcessedMsgId ?? 0
            let watermarkDate = watermarkRecord?.lastProcessedDate
            currentWatermarkMsgId = watermark

            let newMessages = messages
                .filter { msg in
                    if msg.id <= watermark { return false }
                    if let watermarkDate, msg.date <= watermarkDate { return false }
                    return true
                }
                .filter { !isLowSignalNoise($0) }

            guard !newMessages.isEmpty else {
                if !isSilent {
                    lastStatusMessage = "「\(chatTitle)」没有需要抽取的新消息（已跳过已记忆部分）。"
                }
                logger.log("INFO", "[MemorySync] chat=\(chatTitle)(\(chatId)) no new messages after watermark=\(watermark) date=\(String(describing: watermarkDate))")
                return
            }

            // Pre-process Murmur PM bot messages locally (0 LLM cost)
            var llmMessages: [MessageItem] = []
            var botCreated = 0
            var botUpdated = 0
            var botIgnored = 0

            for msg in newMessages {
                switch MurmurPMParser.classifyAndParse(msg) {
                case .ignore:
                    botIgnored += 1
                case .structured(let items):
                    for item in items {
                        let res = try db.upsertBotEvent(
                            externalRef: item.externalRef,
                            chatId: chatId,
                            chatTitle: chatTitle,
                            title: item.title,
                            status: item.status,
                            summary: item.summary,
                            dueDate: item.dueDate,
                            sourceMsgId: msg.id,
                            actorUserId: msg.senderUserId ?? MurmurPMParser.botUserId,
                            actorName: msg.senderName,
                            occurredAt: msg.date
                        )
                        if res.created { botCreated += 1 }
                        if res.updated { botUpdated += 1 }
                    }
                case .passToLLM:
                    llmMessages.append(msg)
                }
            }

            if botCreated > 0 || botUpdated > 0 || botIgnored > 0 {
                logger.log("INFO", "[MemorySync] Bot pre-pass created=\(botCreated) updated=\(botUpdated) ignored=\(botIgnored)")
            }

            if llmMessages.isEmpty {
                if let lastMsg = newMessages.last {
                    try db.advanceWatermark(chatId: chatId, chatTitle: chatTitle, maxMsgId: lastMsg.id, maxMsgDate: lastMsg.date)
                    currentWatermarkMsgId = lastMsg.id
                }
                lastSyncCreatedCount = botCreated
                lastSyncUpdatedCount = botUpdated
                reloadAll()
                if !isSilent {
                    lastStatusMessage = "PM Bot 本地直解析完成：新增 \(botCreated) 个事件，更新 \(botUpdated) 个事件（过滤 \(botIgnored) 条回执/噪音，0 Token 消耗）。"
                }
                return
            }

            let maxPerChunk = max(5, batchMessageCount)
            let maxCharsPerChunk = max(1_000, maxContextChars)
            let chunks = TranscriptBuilder.chunkMessages(llmMessages, maxCount: maxPerChunk, maxChars: maxCharsPerChunk)
            totalChunksCount = chunks.count
            logger.log("INFO", "[MemorySync] Start chat=\(chatTitle)(\(chatId)) totalNew=\(newMessages.count) llmMsgs=\(llmMessages.count) chunks=\(chunks.count) watermark=\(watermark)")

            var totalCreated = botCreated
            var totalUpdated = botUpdated
            var lastUsedModel = config.model

            for (idx, chunk) in chunks.enumerated() {
                while isPaused && !isCancelRequested {
                    syncProgressText = "已暂停（已完成 \(idx)/\(chunks.count) 批，断点 msg_id:\(currentWatermarkMsgId) 已保存）"
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
                if isCancelRequested {
                    lastStatusMessage = "已停止同步（已完成 \(idx)/\(chunks.count) 批，新增 \(totalCreated) 个事件，更新 \(totalUpdated) 个事件，断点已保存）。"
                    return
                }

                currentChunkIndex = idx + 1
                let batchMinId = chunk.first?.id ?? 0
                let batchMaxId = chunk.last?.id ?? watermark
                let batchMaxDate = chunk.map(\.date).max()
                syncProgressText = "正在处理第 \(idx + 1)/\(chunks.count) 批（\(chunk.count) 条消息）..."
                logger.log("INFO", "[MemorySync] Chunk \(idx + 1)/\(chunks.count) msgRange=\(batchMinId)..\(batchMaxId)")

                let validMsgIds = Set(chunk.map(\.id))

                // Read latest active events & known people from DB before EACH chunk
                let activeEvents = try db.fetchActiveEvents(limit: 20)
                let workingMemoryText: String
                if activeEvents.isEmpty {
                    workingMemoryText = "（暂无进行中的历史事件）"
                } else {
                    workingMemoryText = activeEvents.map { ev in
                        let refTag = ev.externalRef.map { "[\($0)] " } ?? ""
                        return "- [event_id: \(ev.eventId)] \(refTag)[\(ev.status.rawValue)] \(ev.title)（来源:\(ev.primaryChatTitle)）: \(ev.summary)"
                    }.joined(separator: "\n")
                }

                let knownPeople = (try? db.fetchAllPeople(limit: 25)) ?? []
                let peopleContextText = knownPeople.isEmpty
                    ? ""
                    : "\n\n【已知人物档案参考】：\n" + knownPeople.map {
                        "- \($0.displayName)(uid:\($0.userId)) [\($0.roleTags)]"
                    }.joined(separator: "\n")

                let (transcript, imageDataURLs) = TranscriptBuilder.buildWithImages(
                    from: chunk,
                    options: options,
                    fileURLResolver: fileURLResolver,
                    maxImages: 3
                )

                let systemPrompt = """
                你是一个工作记忆抽取引擎。请根据【当前未完结的活跃事件（Working Memory）】和【新收到的聊天记录（及附带图片）】，判断应该新建事件还是更新已有事件的状态，并更新人物档案。
                若纯属无意义闲聊，请返回 {"people": [], "events": []}。

                严格返回合法 JSON：
                {
                  "people": [
                    {
                      "user_id": 123456,
                      "display_name": "姓名",
                      "role_tags": "职能/角色标签（可选）",
                      "traits_note": "行为特征或专长补充（可选）"
                    }
                  ],
                  "events": [
                    {
                      "action": "create 或 update",
                      "event_id": "若 action 为 update，必须填入上方 Working Memory 中对应的精确 event_id；若为 create 则为 null",
                      "title": "事件标题",
                      "status": "open | in_progress | blocked | resolved",
                      "summary": "更新后的事件完整当前摘要",
                      "due_date": "结合消息时间戳换算为 YYYY-MM-DD HH:mm 绝对时间，无则为 null",
                      "timeline_note": "本次新消息对事件的推进说明",
                      "actor_user_id": 123456,
                      "actor_name": "推进人姓名",
                      "source_msg_id": 1045,
                      "participants": [
                        {
                          "user_id": 123456,
                          "role": "owner | collaborator | requester | blocker",
                          "commitment": "此人在该事件中的具体任务或承诺",
                          "promised_due_date": "YYYY-MM-DD HH:mm 或 null",
                          "outcome": "pending | completed_on_time | delayed | dropped"
                        }
                      ]
                    }
                  ]
                }
                """

                let userText = """
                【当前活跃事件 Working Memory】：
                \(workingMemoryText)\(peopleContextText)

                【新消息（会话：\(chatTitle)，第 \(idx + 1)/\(chunks.count) 批）】：
                \(transcript)
                """

                let userMessage: OpenAICompatibleProvider.ChatMessage
                if imageDataURLs.isEmpty {
                    userMessage = .init(role: "user", content: userText)
                } else {
                    var parts: [OpenAICompatibleProvider.ContentPart] = [.text(userText)]
                    for imgURL in imageDataURLs {
                        parts.append(.imageURL(imgURL))
                    }
                    userMessage = .init(role: "user", parts: parts)
                }

                let taskKind: AITaskKind = !imageDataURLs.isEmpty
                    ? .vision
                    : (transcript.count > 24_000 ? .longContext : .memoryExtraction)

                let routed = try await router.completeWithRouting(
                    task: taskKind,
                    config: config,
                    messages: [
                        .init(role: "system", content: systemPrompt),
                        userMessage
                    ],
                    temperature: 0.1,
                    jsonMode: imageDataURLs.isEmpty,
                    onStatus: { [weak self] banner in
                        self?.activeModelBanner = banner
                    }
                )
                lastUsedModel = routed.usedModel

                let jsonString = OpenAICompatibleProvider.extractJSONObject(from: routed.content)
                guard let data = jsonString.data(using: .utf8) else {
                    logger.log("ERROR", "[MemorySync] Non-UTF8 JSON raw=\(routed.content.prefix(400))")
                    throw AIProviderError.invalidJSON(routed.content)
                }

                let payload: ExtractionPayload
                do {
                    payload = try JSONDecoder().decode(ExtractionPayload.self, from: data)
                } catch {
                    logger.log("ERROR", "[MemorySync] JSON decode failed: \(error) | raw=\(jsonString.prefix(500))")
                    throw AIProviderError.invalidJSON(jsonString)
                }

                for p in payload.people {
                    guard let uid = p.userId else { continue }
                    let record = PersonRecord(
                        userId: uid,
                        displayName: p.displayName,
                        username: nil,
                        roleTags: p.roleTags ?? "",
                        traitsSummary: p.traitsNote ?? "",
                        lastActiveAt: Foundation.Date()
                    )
                    try db.upsertPerson(record)
                }

                let activeIds = Set(activeEvents.map(\.eventId))
                var chunkCreated = 0
                var chunkUpdated = 0

                // Compute embeddings for all extracted events in this chunk concurrently
                let indexedEvents = Array(payload.events.enumerated())
                let embeddingsByIndex: [Int: Data] = await withTaskGroup(of: (Int, Data?).self) { group in
                    for (evIdx, ev) in indexedEvents {
                        group.addTask { [router] in
                            let embedText = "\(ev.title)\n\(ev.summary)\n\(ev.timelineNote)"
                            let vector = try? await router.embedWithRouting(config: config, text: embedText, inputType: .passage)
                            return (evIdx, vector.map { VectorMath.encode($0) })
                        }
                    }
                    var map: [Int: Data] = [:]
                    for await (evIdx, data) in group {
                        if let data { map[evIdx] = data }
                    }
                    return map
                }

                for (evIdx, ev) in indexedEvents {
                    let cleanTitle = ev.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanSummary = ev.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cleanTitle.isEmpty || !cleanSummary.isEmpty else {
                        logger.log("WARN", "[MemorySync] Skipped empty event item from LLM")
                        continue
                    }
                    let finalTitle = cleanTitle.isEmpty ? String(cleanSummary.prefix(40)) : cleanTitle
                    let finalSummary = cleanSummary.isEmpty ? finalTitle : cleanSummary

                    let safeMsgId = (ev.sourceMsgId.flatMap { validMsgIds.contains($0) ? $0 : nil }) ?? batchMaxId
                    let embedData = embeddingsByIndex[evIdx]

                    let participants: [EventParticipantRecord] = ev.participants.compactMap { spec in
                        guard let uid = spec.userId else { return nil }
                        return EventParticipantRecord(
                            id: nil,
                            eventId: "",
                            userId: uid,
                            role: spec.role,
                            commitment: spec.commitment,
                            promisedDueDate: spec.promisedDueDate,
                            outcome: spec.outcome
                        )
                    }

                    if ev.action.lowercased() == "update",
                       let targetId = ev.eventId,
                       activeIds.contains(targetId) {
                        let timeline = EventTimelineRecord(
                            id: nil,
                            eventId: targetId,
                            chatId: chatId,
                            sourceMsgId: safeMsgId,
                            actorUserId: ev.actorUserId,
                            actorName: ev.actorName ?? "成员",
                            actionNote: ev.timelineNote,
                            occurredAt: Foundation.Date()
                        )
                        let fixedParticipants = participants.map { p -> EventParticipantRecord in
                            var copy = p
                            copy.eventId = targetId
                            return copy
                        }
                        try db.updateExistingEvent(
                            eventId: targetId,
                            newStatus: ev.status,
                            newSummary: finalSummary,
                            newDueDate: ev.dueDate,
                            newEmbedding: embedData,
                            timelineEntry: timeline,
                            participants: fixedParticipants
                        )
                        chunkUpdated += 1
                    } else {
                        let newId = UUID().uuidString
                        let now = Foundation.Date()
                        let eventRecord = EventRecord(
                            eventId: newId,
                            externalRef: nil,
                            primaryChatId: chatId,
                            primaryChatTitle: chatTitle,
                            title: finalTitle,
                            status: ev.status,
                            summary: finalSummary,
                            dueDate: ev.dueDate,
                            embedding: embedData,
                            createdAt: now,
                            updatedAt: now
                        )
                        let timeline = EventTimelineRecord(
                            id: nil,
                            eventId: newId,
                            chatId: chatId,
                            sourceMsgId: safeMsgId,
                            actorUserId: ev.actorUserId,
                            actorName: ev.actorName ?? "成员",
                            actionNote: ev.timelineNote,
                            occurredAt: now
                        )
                        let fixedParticipants = participants.map { p -> EventParticipantRecord in
                            var copy = p
                            copy.eventId = newId
                            return copy
                        }
                        try db.saveNewEvent(
                            event: eventRecord,
                            timelineEntry: timeline,
                            participants: fixedParticipants
                        )
                        chunkCreated += 1
                    }
                }

                totalCreated += chunkCreated
                totalUpdated += chunkUpdated
                lastSyncCreatedCount = totalCreated
                lastSyncUpdatedCount = totalUpdated

                // Persist watermark immediately after each successful chunk!
                try db.advanceWatermark(chatId: chatId, chatTitle: chatTitle, maxMsgId: batchMaxId, maxMsgDate: batchMaxDate)
                currentWatermarkMsgId = batchMaxId
                reloadAll()
                logger.log("INFO", "[MemorySync] Chunk \(idx + 1)/\(chunks.count) saved created=\(chunkCreated) updated=\(chunkUpdated) newWatermark=\(batchMaxId)")

                if idx < chunks.count - 1, requestDelaySeconds > 0, !isCancelRequested {
                    let delaySec = requestDelaySeconds
                    syncProgressText = "已完成第 \(idx + 1)/\(chunks.count) 批，等待 \(String(format: "%.1f", delaySec))s 防限流延时..."
                    let totalTicks = Int((delaySec / 0.1).rounded())
                    for _ in 0..<max(1, totalTicks) {
                        if isCancelRequested { break }
                        try? await Task.sleep(nanoseconds: 100_000_000)
                    }
                }
            }

            if !isSilent {
                lastStatusMessage = "同步完成（共 \(chunks.count) 批，模型：\(lastUsedModel)）：新增 \(totalCreated) 个事件，更新 \(totalUpdated) 个事件。"
            }
        } catch {
            logger.log("ERROR", "[MemorySync] Failed chat=\(chatTitle)(\(chatId)) err=\(error.localizedDescription)")
            if !isSilent {
                lastStatusMessage = "记忆同步失败（已保存前序批次断点）：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - Hybrid Retrieval & Assistant Q&A

    func hybridSearch(query: String, config: AIConfig, topK: Int = 8) async -> [EventRecord] {
        var scoresById: [String: Float] = [:]
        var eventById: [String: EventRecord] = [:]

        // 1. FTS5 keyword recall
        if let ftsMatches = try? db.searchEventsFTS(query: query, limit: topK) {
            for (index, ev) in ftsMatches.enumerated() {
                eventById[ev.eventId] = ev
                scoresById[ev.eventId, default: 0] += Float(topK - index) * 0.15
            }
        }

        // 2. Vector similarity recall (Accelerate vDSP)
        if let queryVec = try? await router.embedWithRouting(config: config, text: query, inputType: .query),
           let allWithEmb = try? db.fetchAllEventsWithEmbeddings() {
            for ev in allWithEmb {
                guard let embData = ev.embedding else { continue }
                let vec = VectorMath.decode(embData)
                let sim = VectorMath.cosineSimilarity(queryVec, vec)
                if sim > 0.25 {
                    eventById[ev.eventId] = ev
                    scoresById[ev.eventId, default: 0] += sim
                }
            }
        }

        // Fallback: if neither FTS nor embeddings matched, return latest active events
        if eventById.isEmpty {
            return (try? db.fetchActiveEvents(limit: topK)) ?? []
        }

        return scoresById
            .sorted { $0.value > $1.value }
            .prefix(topK)
            .compactMap { eventById[$0.key] }
    }

    func askAssistant(
        question: String,
        chatId: Int64? = nil,
        chatTitle: String = "",
        loadedMessages: [MessageItem] = [],
        config: AIConfig,
        rawMessageSearcher: ((String) async -> [MessageItem])? = nil
    ) async -> String {
        isAnswering = true
        defer { isAnswering = false }

        let matchedEvents = await hybridSearch(query: question, config: config, topK: 6)
        let activeEvents = (try? db.fetchActiveEvents(limit: 8)) ?? []
        let allPeople = (try? db.fetchAllPeopleWithStats()) ?? []

        var contextParts: [String] = []

        if let chatId {
            let wm = try? db.fetchWatermark(chatId: chatId, chatTitle: chatTitle)
            let watermarkId = wm?.lastProcessedMsgId ?? 0
            let pendingCount = loadedMessages.filter { $0.id > watermarkId }.count
            let syncedLoadedCount = max(0, loadedMessages.count - pendingCount)
            let chatEventCount = eventsForChat(chatId: chatId, chatTitle: chatTitle).count
            let df = DateFormatter()
            df.dateFormat = "yyyy-MM-dd HH:mm"
            let wmDateStr = wm?.lastProcessedDate.map { df.string(from: $0) } ?? "无"
            contextParts.append("""
            【当前会话记忆同步统计】
            - 会话：\(chatTitle) (chat_id:\(chatId))
            - 当前已加载消息总数：\(loadedMessages.count) 条（其中已沉淀 \(syncedLoadedCount) 条，尚未沉淀 \(pendingCount) 条）
            - 记忆沉淀水位线 msg_id：\(watermarkId)（最后沉淀消息时间：\(wmDateStr)）
            - 当前已沉淀事件数：\(chatEventCount) 个
            - 说明：若用户询问“还有多少条消息未沉淀”，请直接依据上面的“尚未沉淀 \(pendingCount) 条（基于当前已加载的 \(loadedMessages.count) 条消息）”作答，并提示如未加载更早历史则仅统计已加载范围。
            """)
        }

        // Combine matched + active without duplicates
        var seen = Set<String>()
        let combinedEvents = (matchedEvents + activeEvents).filter { seen.insert($0.eventId).inserted }

        if !combinedEvents.isEmpty {
            let eventsText = combinedEvents.prefix(10).map { ev -> String in
                let detail = try? db.fetchEventDetail(eventId: ev.eventId)
                let timelineStr = (detail?.timeline ?? []).map { node in
                    "  * [\(node.actorName)] \(node.actionNote) (msg_id:\(node.sourceMsgId))"
                }.joined(separator: "\n")
                let dueStr = ev.dueDate.map { "截止:\($0)" } ?? ""
                return """
                事件《\(ev.title)》[\(ev.status.displayLabel)] \(dueStr) (来源群:\(ev.primaryChatTitle))
                摘要: \(ev.summary)
                时间线:
                \(timelineStr)
                """
            }.joined(separator: "\n---\n")
            contextParts.append("【相关事件记忆】\n\(eventsText)")
        }

        if !allPeople.isEmpty {
            let peopleText = allPeople.prefix(12).map { p in
                let commitments = p.recentCommitments.prefix(3).map {
                    "\($0.eventTitle)(\($0.role.displayLabel)): \($0.commitment) [\($0.outcome.displayLabel)]"
                }.joined(separator: "; ")
                return "- \(p.person.displayName)(uid:\(p.person.userId)) | 活跃:\(p.activeTaskCount) 完成:\(p.completedTaskCount) 延期:\(p.delayedTaskCount) | \(commitments)"
            }.joined(separator: "\n")
            contextParts.append("【人物与任务档案】\n\(peopleText)")
        }

        if let rawMessageSearcher {
            let keywords = extractSearchKeywords(from: question)
            if !keywords.isEmpty {
                var rawById: [Int64: MessageItem] = [:]
                await withTaskGroup(of: [MessageItem].self) { group in
                    for kw in keywords {
                        group.addTask {
                            await rawMessageSearcher(kw)
                        }
                    }
                    for await batch in group {
                        for msg in batch {
                            rawById[msg.id] = msg
                        }
                    }
                }

                let rawMessages = rawById.values
                    .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    .sorted { $0.date > $1.date }
                    .prefix(10)

                if !rawMessages.isEmpty {
                    let df = DateFormatter()
                    df.dateFormat = "MM-dd HH:mm"
                    let rawText = rawMessages.map { msg in
                        let cleanBody = redactSensitiveTokens(String(msg.text.prefix(400)))
                        return "- [\(df.string(from: msg.date))] \(msg.senderName) (chat_id:\(msg.chatId), msg_id:\(msg.id)): \(cleanBody)"
                    }.joined(separator: "\n")
                    contextParts.append("【TDLib 原文补查片段】\n\(rawText)")
                }
            }
        }

        let systemPrompt = """
        你是用户的 Telegram 个人工作助理。请严格基于下面检索到的【当前会话记忆同步统计】、【事件记忆】、【人物与任务档案】以及【TDLib 原文补查片段】回答用户的问题。
        如果记忆与原文片段中都没有相关记录，请坦诚告知，不要编造。
        回答要条理清晰，必要时指出具体事件状态、负责人和截止时间；引用具体消息或时间线证据时，请在句末附上格式如 [msg:消息ID] 的引用标记（例如 [msg:123456]），方便用户点击跳转原文。
        """

        let userPrompt = """
        \(contextParts.joined(separator: "\n\n"))

        用户问题：\(question)
        """

        do {
            let routed = try await router.completeWithRouting(
                task: .assistantQA,
                config: config,
                messages: [
                    .init(role: "system", content: systemPrompt),
                    .init(role: "user", content: userPrompt)
                ],
                temperature: 0.3,
                jsonMode: false,
                onStatus: { [weak self] banner in
                    self?.activeModelBanner = banner
                }
            )
            let displayQuestion = question
                .replacingOccurrences(of: #"^\[[^\]]+\]\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !routed.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                _ = try? db.saveQARecord(
                    chatId: chatId,
                    chatTitle: chatTitle,
                    question: displayQuestion.isEmpty ? question : displayQuestion,
                    answer: routed.content
                )
                qaHistory = (try? db.fetchQAHistory(limit: 100)) ?? qaHistory
            }
            return routed.content
        } catch {
            return "回答失败：\(error.localizedDescription)"
        }
    }

    func qaHistory(forChatId chatId: Int64) -> [AssistantQARecord] {
        qaHistory.filter { $0.chatId == chatId }
    }

    func deleteQARecord(id: Int64) {
        try? db.deleteQARecord(id: id)
        qaHistory.removeAll { $0.id == id }
    }

    func clearQAHistory(forChatId chatId: Int64? = nil) {
        try? db.clearQAHistory(forChatId: chatId)
        if let chatId {
            qaHistory.removeAll { $0.chatId == chatId }
        } else {
            qaHistory.removeAll()
        }
    }

    static func extractMessageCitations(from text: String) -> [Int64] {
        let pattern = #"(?:msg_id|msg)\s*[:：]\s*(\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        var seen = Set<Int64>()
        var result: [Int64] = []
        for match in regex.matches(in: text, range: nsRange) {
            guard match.numberOfRanges > 1,
                  let range = Range(match.range(at: 1), in: text),
                  let id = Int64(text[range]) else { continue }
            if seen.insert(id).inserted {
                result.append(id)
            }
        }
        return result
    }

    private func extractSearchKeywords(from question: String) -> [String] {
        let cleaned = question
            .replacingOccurrences(of: #"^\[[^\]]+\]\s*"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [] }

        var candidates: [String] = []
        // 1. Extract alphanumeric codes, PR numbers (#123), error tokens, or English words (>= 2 chars)
        let tokenPattern = #"#\d+|[A-Za-z0-9_.-]{2,}"#
        if let regex = try? NSRegularExpression(pattern: tokenPattern) {
            let nsRange = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
            for match in regex.matches(in: cleaned, range: nsRange) {
                if let range = Range(match.range, in: cleaned) {
                    let token = String(cleaned[range])
                    if !candidates.contains(token) {
                        candidates.append(token)
                    }
                }
            }
        }

        // 2. Fallback: extract meaningful Chinese keyword segments if no ASCII tokens matched
        if candidates.isEmpty {
            let stopWords: Set<String> = ["请问", "一下", "什么", "怎么", "为什么", "有没有", "最近", "关于", "哪个", "哪里", "谁", "多少", "情况", "进展", "问题", "报错", "记录"]
            let separators = CharacterSet.punctuationCharacters
                .union(.whitespacesAndNewlines)
                .union(.symbols)
            let parts = cleaned.components(separatedBy: separators)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { $0.count >= 2 && !stopWords.contains($0) }
            for p in parts {
                if !candidates.contains(p) {
                    candidates.append(String(p.prefix(12)))
                }
            }
        }

        return Array(candidates.prefix(3))
    }

    private func redactSensitiveTokens(_ text: String) -> String {
        var result = text
        let patterns = [
            #"nvapi-[A-Za-z0-9_-]+"#,
            #"sk-[A-Za-z0-9_-]+"#,
            #"Bearer\s+[A-Za-z0-9._-]+"#
        ]
        for pattern in patterns {
            result = result.replacingOccurrences(of: pattern, with: "[REDACTED]", options: .regularExpression)
        }
        return result
    }

    private func isLowSignalNoise(_ msg: MessageItem) -> Bool {
        if msg.replyToMessageId != nil { return false }
        let trimmed = msg.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && msg.contentTypeLabel == "Sticker" { return true }
        let noiseSet: Set<String> = ["+1", "ok", "OK", "收到", "好的", "嗯", "哈哈", "哈哈哈", "666", "👍"]
        if noiseSet.contains(trimmed) { return true }
        return false
    }
}
