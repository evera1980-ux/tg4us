import SwiftUI

struct MemoryHubSheet: View {
    let chatId: Int64
    let chatTitle: String
    let messages: [MessageItem]
    var fileURLResolver: ((Int) -> URL?)? = nil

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
    }

    // MARK: - Results Tab

    private var resultsView: some View {
        VStack(spacing: 0) {
            Picker("", selection: $resultTab) {
                ForEach(ResultSubTab.allCases) { sub in
                    Text(sub.rawValue).tag(sub)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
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
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                TextField("针对本会话记忆提问...", text: $questionText)
                    .textFieldStyle(.roundedBorder)
                Button {
                    let q = questionText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !q.isEmpty else { return }
                    Task {
                        assistantAnswer = await memory.askAssistant(question: "[\(chatTitle)] \(q)", config: aiService.config)
                    }
                } label: {
                    Text(memory.isAnswering ? "思考中..." : "提问")
                }
                .buttonStyle(.borderedProminent)
                .disabled(memory.isAnswering || questionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal)
            .padding(.top, 12)

            if assistantAnswer.isEmpty {
                Spacer()
                ContentUnavailableView(
                    "Memory 助理问答",
                    systemImage: "sparkles.rectangle.stack",
                    description: Text("输入问题，AI 将结合已沉淀的事件与人物记录作答。")
                )
                Spacer()
            } else {
                ScrollView {
                    Text(assistantAnswer)
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
            }
        }
    }
}
