import Foundation

enum ChatAnalysisScope: String, CaseIterable, Identifiable {
    case unread = "未读消息"
    case last24Hours = "最近 24 小时"
    case last7Days = "最近 7 天"
    case recent50 = "最近 50 条"
    case recent150 = "最近 150 条"

    var id: String { rawValue }
}

@MainActor
final class ChatAnalysisService: ObservableObject {
    @Published var config: AIConfig
    @Published var isAnalyzing = false
    @Published var analysisProgressText: String?
    @Published var lastError: String?
    @Published var activeModelBanner: ModelCallBanner?
    @Published var summariesByChat: [Int64: [ChatSummaryRecord]] = [:]

    private let provider = OpenAICompatibleProvider()
    private let router = SmartAIRouter()
    private let logger = AILogger.shared
    private let db = MemoryDatabase.shared

    init() {
        self.config = AIConfigStore.load()
    }

    func updateConfig(_ newConfig: AIConfig) {
        self.config = newConfig
        AIConfigStore.save(newConfig)
    }

    func testConnection() async -> Result<String, Error> {
        do {
            let reply = try await provider.complete(
                config: config,
                messages: [
                    .init(role: "user", content: "Reply with exactly: OK")
                ],
                temperature: 0,
                jsonMode: false
            )
            logger.log("INFO", "[TestConnection] Success model=\(config.model)")
            return .success(reply.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            logger.log("ERROR", "[TestConnection] Failed model=\(config.model) err=\(error.localizedDescription)")
            return .failure(error)
        }
    }

    func loadSummaries(forChatId chatId: Int64) {
        if let list = try? db.fetchChatSummaries(forChatId: chatId, limit: 20) {
            summariesByChat[chatId] = list
        }
    }

    func deleteSummary(id: Int64, chatId: Int64) {
        try? db.deleteChatSummary(id: id)
        loadSummaries(forChatId: chatId)
    }

    func clearSummaries(forChatId chatId: Int64) {
        try? db.clearChatSummaries(forChatId: chatId)
        summariesByChat[chatId] = []
    }

    func markdownText(for result: ChatAnalysisResult, chatTitle: String, scopeLabel: String, createdAt: Foundation.Date? = nil) -> String {
        var lines: [String] = ["# \(chatTitle) · AI 总结（\(scopeLabel)）"]
        if let createdAt {
            let df = DateFormatter()
            df.dateFormat = "yyyy-MM-dd HH:mm"
            lines.append("> 生成时间：\(df.string(from: createdAt))")
        }
        lines.append("")
        lines.append("## 核心总览")
        lines.append(result.overallSummary.isEmpty ? "暂无总览" : result.overallSummary)
        lines.append("")
        lines.append("## 事件脉络 (\(result.events.count))")
        if result.events.isEmpty {
            lines.append("- 暂无独立事件")
        } else {
            for ev in result.events {
                let due = ev.dueDate.map { " | 截止：\($0)" } ?? ""
                let people = ev.participants.isEmpty ? "" : " | 参与人：\(ev.participants.joined(separator: ", "))"
                lines.append("- **\(ev.title)** [\(ev.status.displayLabel)]\(people)\(due)")
                if !ev.summary.isEmpty {
                    lines.append("  \(ev.summary)")
                }
            }
        }
        lines.append("")
        lines.append("## 群聊人物动态 (\(result.people.count))")
        if result.people.isEmpty {
            lines.append("- 暂无显著人物动态")
        } else {
            for p in result.people {
                lines.append("- **\(p.name)**：\(p.roleOrState)")
                for item in p.keyContributions {
                    lines.append("  - \(item)")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    func analyze(
        chatId: Int64,
        chatTitle: String,
        messages: [MessageItem],
        scope: ChatAnalysisScope = .recent150,
        lastReadInboxMessageId: Int64 = 0,
        options: AIExecutionOptions = AIExecutionOptions(),
        fileURLResolver: ((Int) -> URL?)? = nil
    ) async -> ChatAnalysisResult? {
        isAnalyzing = true
        lastError = nil
        analysisProgressText = nil
        defer {
            isAnalyzing = false
            analysisProgressText = nil
        }

        try? db.bindSeedWatermarkIfNeeded(chatId: chatId, chatTitle: chatTitle)
        let watermark = try? db.fetchWatermark(chatId: chatId, chatTitle: chatTitle)
        let storedEvents = (try? db.fetchEvents(forChatId: chatId, chatTitle: chatTitle, limit: 25)) ?? []
        let knownPeople = (try? db.fetchAllPeople(limit: 25)) ?? []

        let peopleContextText = knownPeople.isEmpty
            ? ""
            : "【已知人物档案（只读参考）】：\n" + knownPeople.map {
                "- \($0.displayName)(uid:\($0.userId)) [\($0.roleTags)]：\($0.traitsSummary)"
            }.joined(separator: "\n")

        // Memory-First path when using default full recent scope and stored Memory already exists
        if scope == .recent150, !storedEvents.isEmpty {
            let wmId = watermark?.lastProcessedMsgId ?? 0
            let wmDate = watermark?.lastProcessedDate

            let unsyncedTail = messages.filter { msg in
                if msg.id <= wmId { return false }
                if let wmDate, msg.date <= wmDate { return false }
                return true
            }

            let eventsContext = storedEvents.map { ev -> String in
                let detail = try? db.fetchEventDetail(eventId: ev.eventId)
                let timelineNotes = (detail?.timeline.suffix(2) ?? []).map {
                    "  * [\($0.actorName)] \($0.actionNote)"
                }.joined(separator: "\n")
                let dueStr = ev.dueDate.map { "截止:\($0)" } ?? ""
                return "- 《\(ev.title)》[\(ev.status.displayLabel)] \(dueStr)\n  摘要: \(ev.summary)\n\(timelineNotes)"
            }.joined(separator: "\n")

            logger.log("INFO", "[ChatAnalysis] Memory-First chat=\(chatTitle)(\(chatId)) storedEvents=\(storedEvents.count) unsyncedTail=\(unsyncedTail.count)")

            let finalResult: ChatAnalysisResult?
            if unsyncedTail.isEmpty {
                analysisProgressText = "正在从 Memory 快速生成「\(chatTitle)」脉络总览..."
                finalResult = await runSingleSynthesis(
                    chatTitle: chatTitle,
                    memoryContext: "【已沉淀事件记忆】：\n\(eventsContext)\n\n\(peopleContextText)",
                    transcript: "（水位线之后暂无新的未处理消息，请直接基于以上已沉淀记忆整合输出结构化总结。）",
                    imageDataURLs: [],
                    isMemoryBacked: true
                )
            } else {
                analysisProgressText = "已命中 \(storedEvents.count) 条 Memory 记忆，正在合并最新 \(unsyncedTail.count) 条增量消息..."
                let (transcript, imageDataURLs) = TranscriptBuilder.buildWithImages(
                    from: Array(unsyncedTail.suffix(60)),
                    options: options,
                    fileURLResolver: fileURLResolver,
                    maxImages: 3
                )
                finalResult = await runSingleSynthesis(
                    chatTitle: chatTitle,
                    memoryContext: "【已沉淀事件记忆】：\n\(eventsContext)\n\n\(peopleContextText)",
                    transcript: transcript,
                    imageDataURLs: imageDataURLs,
                    isMemoryBacked: true
                )
            }
            if let finalResult {
                _ = try? db.saveChatSummary(chatId: chatId, chatTitle: chatTitle, scopeLabel: scope.rawValue, result: finalResult)
                loadSummaries(forChatId: chatId)
            }
            return finalResult
        }

        // Targeted scope path (Unread / 24h / 7d / 50 / Cold-start 150)
        let targetMessages: [MessageItem]
        switch scope {
        case .unread:
            let unread = lastReadInboxMessageId > 0 ? messages.filter { $0.id > lastReadInboxMessageId } : []
            if unread.isEmpty {
                lastError = "当前已加载消息中没有未读消息，可切换为「最近 24 小时」或「最近 50 条」。"
                return nil
            }
            targetMessages = Array(unread.suffix(150))
        case .last24Hours:
            let cutoff = Foundation.Date().addingTimeInterval(-86_400)
            let filtered = messages.filter { $0.date >= cutoff }
            if filtered.isEmpty {
                lastError = "最近 24 小时内暂无已加载消息。"
                return nil
            }
            targetMessages = Array(filtered.suffix(150))
        case .last7Days:
            let cutoff = Foundation.Date().addingTimeInterval(-7 * 86_400)
            let filtered = messages.filter { $0.date >= cutoff }
            if filtered.isEmpty {
                lastError = "最近 7 天内暂无已加载消息。"
                return nil
            }
            targetMessages = Array(filtered.suffix(150))
        case .recent50:
            targetMessages = Array(messages.suffix(50))
        case .recent150:
            targetMessages = Array(messages.suffix(150))
        }

        guard !targetMessages.isEmpty else {
            lastError = "当前会话暂无消息可供分析。"
            return nil
        }

        let maxPerChunk = (options.includeImages || options.includeVideo) ? 35 : 50
        let maxCharsPerChunk = (options.includeImages || options.includeVideo) ? 8_000 : 12_000
        let chunks = TranscriptBuilder.chunkMessages(targetMessages, maxCount: maxPerChunk, maxChars: maxCharsPerChunk)
        logger.log("INFO", "[ChatAnalysis] Scope=\(scope.rawValue) chat=\(chatTitle) msgs=\(targetMessages.count) chunks=\(chunks.count)")

        var rollingResult: ChatAnalysisResult?

        do {
            for (idx, chunk) in chunks.enumerated() {
                analysisProgressText = chunks.count > 1
                    ? "正在分段梳理第 \(idx + 1)/\(chunks.count) 批（\(chunk.count) 条消息）..."
                    : "正在梳理「\(chatTitle)」（\(scope.rawValue)，\(chunk.count) 条消息）..."

                let (transcript, imageDataURLs) = TranscriptBuilder.buildWithImages(
                    from: chunk,
                    options: options,
                    fileURLResolver: fileURLResolver,
                    maxImages: 3
                )

                var priorContext = peopleContextText
                if let prev = rollingResult {
                    let prevEvents = prev.events.map { "- \($0.title) [\($0.status.rawValue)]: \($0.summary)" }.joined(separator: "\n")
                    priorContext += "\n\n【前序批次已梳理出的脉络（请在此基础上合并/更新）】：\n总览：\(prev.overallSummary)\n事件：\n\(prevEvents)"
                }

                guard let decoded = try await executeAnalysisCall(
                    chatTitle: "\(chatTitle)（\(scope.rawValue) · 第 \(idx + 1)/\(chunks.count) 批）",
                    memoryContext: priorContext,
                    transcript: transcript,
                    imageDataURLs: imageDataURLs
                ) else {
                    continue
                }
                rollingResult = decoded
            }
            if let rollingResult {
                _ = try? db.saveChatSummary(chatId: chatId, chatTitle: chatTitle, scopeLabel: scope.rawValue, result: rollingResult)
                loadSummaries(forChatId: chatId)
            }
            return rollingResult
        } catch {
            logger.log("ERROR", "[ChatAnalysis] Failed chat=\(chatTitle) err=\(error.localizedDescription)")
            lastError = error.localizedDescription
            return nil
        }
    }

    private func runSingleSynthesis(
        chatTitle: String,
        memoryContext: String,
        transcript: String,
        imageDataURLs: [String],
        isMemoryBacked: Bool
    ) async -> ChatAnalysisResult? {
        do {
            return try await executeAnalysisCall(
                chatTitle: isMemoryBacked ? "\(chatTitle)（Memory + 最新增量）" : chatTitle,
                memoryContext: memoryContext,
                transcript: transcript,
                imageDataURLs: imageDataURLs
            )
        } catch {
            logger.log("ERROR", "[ChatAnalysis] Synthesis failed chat=\(chatTitle) err=\(error.localizedDescription)")
            lastError = error.localizedDescription
            return nil
        }
    }

    private func executeAnalysisCall(
        chatTitle: String,
        memoryContext: String,
        transcript: String,
        imageDataURLs: [String]
    ) async throws -> ChatAnalysisResult? {
        let systemPrompt = """
        你是一个精准的个人助理，负责整合【已沉淀的记忆上下文】与【新聊天记录（含附带图片）】，梳理事情的来龙去脉，并分辨每个参与者的身份、时间与状态。
        输入格式说明：
        每条消息包含 [绝对时间] [msg:消息ID] 可选[reply_to:被回复消息ID] 发送者(uid:用户ID): 内容。标记 [ME] 表示当前用户自己。

        请严格输出一个合法的 JSON 对象（不要输出多余解释），结构如下：
        {
          "overall_summary": "一句话总结完整核心进展与重点",
          "events": [
            {
              "title": "独立事件或议题名称（简短清晰）",
              "status": "open | in_progress | blocked | resolved",
              "summary": "该事件的前因后果、关键结论或当前卡点",
              "participants": ["参与人姓名"],
              "due_date": "如有明确或相对时间（如明天/下周二），请结合消息时间戳换算为 YYYY-MM-DD HH:mm 绝对时间，否则为 null",
              "source_message_ids": [相关消息ID数字]
            }
          ],
          "people": [
            {
              "user_id": 123456,
              "name": "群成员姓名",
              "role_or_state": "TA在对话中的角色、当前状态或立场",
              "key_contributions": ["关键发言、承诺或负责事项"]
            }
          ]
        }
        """

        let userText = """
        会话名称：\(chatTitle)
        \(memoryContext)

        聊天记录：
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
            : (transcript.count > 24_000 ? .longContext : .fastSummary)

        let routed = try await router.completeWithRouting(
            task: taskKind,
            config: config,
            messages: [
                .init(role: "system", content: systemPrompt),
                userMessage
            ],
            temperature: 0.2,
            jsonMode: imageDataURLs.isEmpty,
            validator: { rawOutput in
                _ = try Self.decodeAndValidateResult(from: rawOutput, modelName: "candidate")
            },
            onStatus: { [weak self] banner in
                self?.activeModelBanner = banner
            }
        )

        return try Self.decodeAndValidateResult(from: routed.content, modelName: routed.usedModel)
    }

    private static func decodeAndValidateResult(from raw: String, modelName: String) throws -> ChatAnalysisResult {
        let jsonString = OpenAICompatibleProvider.extractJSONObject(from: raw)
        guard let data = jsonString.data(using: .utf8) else {
            throw AIProviderError.invalidJSON(raw)
        }
        let decoded = try JSONDecoder().decode(ChatAnalysisResult.self, from: data)
        if decoded.overallSummary.isEmpty && decoded.events.isEmpty && decoded.people.isEmpty {
            AILogger.shared.log("WARN", "[ChatAnalysis] Empty decoded summary from model=\(modelName) raw=\(String(raw.prefix(300)))")
            let plainText = raw
                .replacingOccurrences(of: #"<think>[\s\S]*?</think>"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !plainText.isEmpty && plainText != "{}" && plainText != "[]" {
                return ChatAnalysisResult(overallSummary: plainText, events: [], people: [])
            }
            throw AIProviderError.invalidJSON("模型 \(modelName) 返回了空总结内容，已触发备选模型切换。")
        }
        return decoded
    }
}
