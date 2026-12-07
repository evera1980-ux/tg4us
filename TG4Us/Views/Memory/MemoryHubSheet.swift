import SwiftUI

struct MemoryHubSheet: View {
    let chatId: Int64
    let chatTitle: String
    let messages: [MessageItem]
    var fileURLResolver: ((Int) -> URL?)? = nil

    @EnvironmentObject private var telegram: TelegramService
    @EnvironmentObject private var memory: MemoryService
    @EnvironmentObject private var aiService: ChatAnalysisService
    @Environment(\.dismiss) private var dismiss

    enum MainTab: String, CaseIterable, Identifiable {
        case settings = "设置"
        case results = "结果"
        var id: String { rawValue }
    }

    enum ResultSubTab: String, CaseIterable, Identifiable {
        case events = "事件看板"
        case people = "人物档案"
        case ask = "助理问答"
        var id: String { rawValue }
    }

    @State private var mainTab: MainTab = .settings
    @State private var resultTab: ResultSubTab = .events
    @State private var options = AIExecutionOptions()
    @State private var eventFilter: String = "全部"
    @State private var questionText: String = ""
    @State private var assistantAnswer: String = ""
    @State private var showAdvancedSettings = false
    @State private var batchCountInput: String = ""
    @State private var maxCharsInput: String = ""
    @State private var delaySecondsInput: String = ""

    private var averageMessageChars: Int {
        let samples = messages
            .suffix(200)
            .map { $0.displayBody.count + 24 } // +24 chars for timestamp & sender prefix
        guard !samples.isEmpty else { return 80 }
        let total = samples.reduce(0, +)
        return max(30, total / samples.count)
    }

    private var parsedBatchCount: Int {
        max(1, min(500, Int(batchCountInput.trimmingCharacters(in: .whitespacesAndNewlines)) ?? memory.batchMessageCount))
    }

    private var parsedMaxChars: Int {
        max(1_000, min(200_000, Int(maxCharsInput.trimmingCharacters(in: .whitespacesAndNewlines)) ?? memory.maxContextChars))
    }

    private var estimatedCharsForBatch: Int {
        parsedBatchCount * averageMessageChars
    }

    private var estimatedBatchForContext: Int {
        max(1, parsedMaxChars / max(1, averageMessageChars))
    }

    private var isChatEnabled: Bool {
        memory.enabledChatIds.contains(chatId)
    }

    private var isAutoSyncEnabled: Bool {
        memory.autoSyncChatIds.contains(chatId)
    }

    private var chatEvents: [EventRecord] {
        let all = memory.eventsForChat(chatId: chatId, chatTitle: chatTitle)
        switch eventFilter {
        case "进行中":
            return all.filter { $0.status == .open || $0.status == .inProgress }
        case "阻塞":
            return all.filter { $0.status == .blocked }
        case "已完成":
            return all.filter { $0.status == .resolved || $0.status == .archived }
        default:
            return all
        }
    }

    private var chatPeople: [PersonWorkloadSummary] {
        memory.peopleForChat(chatId: chatId, chatTitle: chatTitle)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $mainTab) {
                    ForEach(MainTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 10)

                Divider()

                if mainTab == .settings {
                    settingsView
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                } else {
                    resultsView
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .navigationTitle("记忆沉淀 · \(chatTitle)")
            .platformInlineNavTitle()
            .platformKeyboardDoneToolbar()
            .toolbar {
                ToolbarItem(placement: .platformTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 600)
        #endif
    }

    // MARK: - Settings Tab

    private var settingsView: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Label("记忆沉淀 (Memory Sync)", systemImage: "brain.head.profile")
                        .font(.headline)
                    Text("从「\(chatTitle)」的聊天记录中增量提取事件、人物关系与关键决策，并写入本会话专属长期记忆。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("当前已加载消息：\(messages.count) 条")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            Section("会话记忆开关") {
                Toggle("允许此会话写入长期 Memory", isOn: Binding(
                    get: { isChatEnabled },
                    set: { _ in memory.toggleChatMemory(chatId: chatId, chatTitle: chatTitle) }
                ))

                Toggle("有新消息时自动沉淀到 Memory", isOn: Binding(
                    get: { isAutoSyncEnabled },
                    set: { _ in memory.toggleAutoSync(chatId: chatId, chatTitle: chatTitle) }
                ))
                .disabled(!isChatEnabled)
            }

            Section {
                Toggle("包含图片内容", isOn: $options.includeImages)
                Toggle("包含语音消息", isOn: $options.includeAudio)
                Toggle("包含视频内容", isOn: $options.includeVideo)
            } header: {
                Text("多模态分析选项")
            } footer: {
                Text("开启图片/语音/视频识别会显著增加 Token 消耗与处理耗时；关闭则仅分析文本消息。")
            }

            Section {
                DisclosureGroup("高级设置（批处理与防限流）", isExpanded: $showAdvancedSettings) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("每批次消息数量")
                            Spacer()
                            TextField("50", text: $batchCountInput)
                                .textFieldStyle(.roundedBorder)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 90)
                                #if os(iOS)
                                .keyboardType(.numberPad)
                                #endif
                                .onChange(of: batchCountInput) { _, newValue in
                                    if let val = Int(newValue.trimmingCharacters(in: .whitespacesAndNewlines)), val >= 5 {
                                        memory.batchMessageCount = min(500, val)
                                    }
                                }
                            Text("条")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 6) {
                            Text("预估上下文：约 \(estimatedCharsForBatch) 字符（~\(max(1, estimatedCharsForBatch / 2)) Tokens，按均值 \(averageMessageChars) 字/条）")
                                .font(.caption2)
                                .foregroundStyle(.blue)
                            Spacer()
                            Button("填入上下文") {
                                let clamped = max(1_000, min(200_000, estimatedCharsForBatch))
                                memory.maxContextChars = clamped
                                maxCharsInput = "\(clamped)"
                            }
                            .font(.caption2)
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }

                        Text("单批消息越多，总请求次数越少；但单次内容过密可能遗漏细节，建议 25~60 条。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("单批上下文大小")
                            Spacer()
                            TextField("12000", text: $maxCharsInput)
                                .textFieldStyle(.roundedBorder)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 90)
                                #if os(iOS)
                                .keyboardType(.numberPad)
                                #endif
                                .onChange(of: maxCharsInput) { _, newValue in
                                    if let val = Int(newValue.trimmingCharacters(in: .whitespacesAndNewlines)), val >= 1_000 {
                                        memory.maxContextChars = min(200_000, val)
                                    }
                                }
                            Text("字符")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 6) {
                            Text("约合 ~\(max(1, parsedMaxChars / 2)) Tokens；按当前会话均值约可容纳 \(estimatedBatchForContext) 条/批")
                                .font(.caption2)
                                .foregroundStyle(.blue)
                            Spacer()
                            Button("填入条数") {
                                let clamped = max(5, min(500, estimatedBatchForContext))
                                memory.batchMessageCount = clamped
                                batchCountInput = "\(clamped)"
                            }
                            .font(.caption2)
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }

                        Text("增大上下文上限可保留更完整的连续语境并减少分片数，但单次 Token 消耗更高，小窗口模型可能截断或超时。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("每次请求延时")
                            Spacer()
                            TextField("1.0", text: $delaySecondsInput)
                                .textFieldStyle(.roundedBorder)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 90)
                                #if os(iOS)
                                .keyboardType(.decimalPad)
                                #endif
                                .onChange(of: delaySecondsInput) { _, newValue in
                                    if let val = Double(newValue.trimmingCharacters(in: .whitespacesAndNewlines)), val >= 0 {
                                        memory.requestDelaySeconds = min(60.0, val)
                                    }
                                }
                            Text("秒")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Text("批次之间的冷却等待时间。适当增大可显著降低高频请求触发 429 限流或封号风险；设为 0 秒最快但最易限流。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)

                    Button("恢复默认高级参数") {
                        memory.resetAdvancedSyncSettings()
                        syncInputsFromMemory()
                    }
                    .font(.caption)
                }
            }
            .onAppear {
                syncInputsFromMemory()
            }

            if let banner = memory.activeModelBanner {
                Section("当前调用模型") {
                    ModelBannerView(banner: banner)
                }
            }

            Section("提取任务控制") {
                if memory.isSyncing {
                    VStack(alignment: .leading, spacing: 8) {
                        if memory.totalChunksCount > 0 {
                            ProgressView(
                                value: Double(memory.currentChunkIndex),
                                total: Double(max(1, memory.totalChunksCount))
                            )
                            Text("分片进度：\(memory.currentChunkIndex) / \(memory.totalChunksCount)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ProgressView()
                        }

                        if let text = memory.syncProgressText {
                            Text(text)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 12) {
                            if memory.isPaused {
                                Button {
                                    memory.resumeSync()
                                } label: {
                                    Label("继续", systemImage: "play.fill")
                                }
                                .buttonStyle(.borderedProminent)
                            } else {
                                Button {
                                    memory.pauseSync()
                                } label: {
                                    Label("暂停", systemImage: "pause.fill")
                                }
                                .buttonStyle(.bordered)
                            }

                            Button(role: .destructive) {
                                memory.cancelSync()
                            } label: {
                                Label("停止", systemImage: "stop.fill")
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(.vertical, 4)
                } else {
                    Button {
                        startMemorySync()
                    } label: {
                        Label("开始沉淀记忆", systemImage: "sparkles")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(messages.isEmpty)

                    if let text = memory.syncProgressText, !text.isEmpty {
                        Text(text)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if memory.lastSyncCreatedCount > 0 || memory.lastSyncUpdatedCount > 0 {
                        Text("最近一次：新增 \(memory.lastSyncCreatedCount) 条事件，更新 \(memory.lastSyncUpdatedCount) 条事件")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .platformScrollDismissesKeyboard()
    }

    private func syncInputsFromMemory() {
        batchCountInput = "\(memory.batchMessageCount)"
        maxCharsInput = "\(memory.maxContextChars)"
        delaySecondsInput = String(format: "%.1f", memory.requestDelaySeconds)
    }

    private func startMemorySync() {
        if !isChatEnabled {
            memory.toggleChatMemory(chatId: chatId, chatTitle: chatTitle)
        }
        Task {
            await memory.syncChatMemory(
                chatId: chatId,
                chatTitle: chatTitle,
                messages: messages,
                config: aiService.config,
                options: options,
                fileURLResolver: fileURLResolver
            )
        }
    }

    // MARK: - Results Tab

    private var resultsView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("", selection: $resultTab) {
                    ForEach(ResultSubTab.allCases) { sub in
                        Text(sub.rawValue).tag(sub)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)

                if memory.isSyncing {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        if memory.isPaused {
                            Button {
                                memory.resumeSync()
                            } label: {
                                Label("继续", systemImage: "play.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        } else {
                            Button {
                                memory.pauseSync()
                            } label: {
                                Label("暂停", systemImage: "pause.fill")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        Button(role: .destructive) {
                            memory.cancelSync()
                        } label: {
                            Image(systemName: "stop.fill")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } else {
                    Button {
                        startMemorySync()
                    } label: {
                        Label("沉淀记忆", systemImage: "sparkles")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(messages.isEmpty)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)

            Divider()

            Group {
                switch resultTab {
                case .events:
                    eventsListView
                case .people:
                    peopleListView
                case .ask:
                    askView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            memory.reloadAll()
        }
    }

    private var eventsListView: some View {
        VStack(spacing: 0) {
            Picker("", selection: $eventFilter) {
                Text("全部").tag("全部")
                Text("进行中").tag("进行中")
                Text("阻塞").tag("阻塞")
                Text("已完成").tag("已完成")
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 6)

            if chatEvents.isEmpty {
                ContentUnavailableView(
                    "暂无本会话事件",
                    systemImage: "tray",
                    description: Text("请切换到「设置」Tab 启动记忆沉淀，或调整筛选条件。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(chatEvents) { event in
                    NavigationLink(destination: EventDetailView(eventId: event.id)) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(event.title)
                                    .font(.headline)
                                    .lineLimit(1)
                                Spacer()
                                Text(event.status.displayLabel)
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.secondaryFill)
                                    .clipShape(Capsule())
                            }
                            if !event.summary.isEmpty {
                                Text(event.summary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    private var peopleListView: some View {
        Group {
            if chatPeople.isEmpty {
                ContentUnavailableView(
                    "暂无本会话人物档案",
                    systemImage: "person.2",
                    description: Text("本会话尚未沉淀出关联人物与职责记录。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(chatPeople) { person in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(person.person.displayName)
                                .font(.headline)
                            Spacer()
                            Text("进行中 \(person.activeTaskCount) · 已完成 \(person.completedTaskCount)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if !person.person.roleTags.isEmpty {
                            Text(person.person.roleTags)
                                .font(.caption)
                                .foregroundStyle(.blue)
                        }
                        if !person.person.traitsSummary.isEmpty {
                            Text(person.person.traitsSummary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        if person.delayedTaskCount > 0 {
                            Text("延期事项：\(person.delayedTaskCount)")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private var askView: some View {
        let history = memory.qaHistory(forChatId: chatId)

        return VStack(spacing: 12) {
            HStack(spacing: 8) {
                TextField("针对本会话记忆提问...", text: $questionText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        hideKeyboard()
                    }
                Button {
                    let q = questionText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !q.isEmpty else { return }
                    questionText = ""
                    hideKeyboard()
                    Task {
                        assistantAnswer = await memory.askAssistant(
                            question: "[\(chatTitle)] \(q)",
                            chatId: chatId,
                            chatTitle: chatTitle,
                            loadedMessages: messages,
                            config: aiService.config,
                            rawMessageSearcher: { query in
                                await telegram.searchChatMessages(chatId: chatId, query: query, limit: 8)
                            }
                        )
                    }
                } label: {
                    Text(memory.isAnswering ? "思考中..." : "提问")
                }
                .buttonStyle(.borderedProminent)
                .disabled(memory.isAnswering || questionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal)
            .padding(.top, 12)

            if assistantAnswer.isEmpty && history.isEmpty {
                Spacer()
                ContentUnavailableView(
                    "Memory 助理问答",
                    systemImage: "sparkles.rectangle.stack",
                    description: Text("输入问题，AI 将结合已沉淀的事件与人物记录作答，并自动保存问答历史。")
                )
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if !assistantAnswer.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(assistantAnswer)
                                    .font(.body)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                let citedIds = MemoryService.extractMessageCitations(from: assistantAnswer)
                                if !citedIds.isEmpty {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text("引用原文溯源")
                                            .font(.caption.bold())
                                            .foregroundStyle(.secondary)
                                        ScrollView(.horizontal, showsIndicators: false) {
                                            HStack(spacing: 8) {
                                                ForEach(citedIds, id: \.self) { msgId in
                                                    Button {
                                                        telegram.jumpToMessage(chatId: chatId, messageId: msgId)
                                                        dismiss()
                                                    } label: {
                                                        Label("跳转消息 #\(String(msgId))", systemImage: "arrow.up.right.square")
                                                            .font(.caption)
                                                            .padding(.horizontal, 10)
                                                            .padding(.vertical, 5)
                                                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                                                    }
                                                    .buttonStyle(.plain)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            .padding(12)
                            .background(Color.secondaryFill, in: RoundedRectangle(cornerRadius: 10))
                        }

                        if !history.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("问答历史 (\(history.count))")
                                        .font(.caption.bold())
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Button("清空历史", role: .destructive) {
                                        memory.clearQAHistory(forChatId: chatId)
                                    }
                                    .font(.caption)
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.red)
                                }

                                ForEach(history) { item in
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Text(item.question)
                                                .font(.subheadline.weight(.medium))
                                                .lineLimit(2)
                                            Spacer()
                                            Text(item.createdAt, format: .dateTime.month().day().hour().minute())
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                            if let id = item.id {
                                                Button {
                                                    memory.deleteQARecord(id: id)
                                                } label: {
                                                    Image(systemName: "trash")
                                                        .font(.caption2)
                                                        .foregroundStyle(.secondary)
                                                }
                                                .buttonStyle(.plain)
                                            }
                                        }
                                        Text(item.answer)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(3)
                                    }
                                    .padding(10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.tertiaryFill, in: RoundedRectangle(cornerRadius: 8))
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        assistantAnswer = item.answer
                                    }
                                }
                            }
                        }
                    }
                    .padding()
                }
                .platformScrollDismissesKeyboard()
                .onTapGesture {
                    hideKeyboard()
                }
            }
        }
    }
}
