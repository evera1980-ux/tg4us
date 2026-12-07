import SwiftUI

struct ChatAnalysisSheet: View {
    @EnvironmentObject var telegram: TelegramService
    @EnvironmentObject var aiService: ChatAnalysisService
    @Environment(\.dismiss) private var dismiss

    let chatId: Int64
    let chatTitle: String
    let messages: [MessageItem]

    enum MainTab: String, CaseIterable, Identifiable {
        case settings = "设置"
        case results = "结果"
        var id: String { rawValue }
    }

    @State private var mainTab: MainTab = .settings
    @State private var options = AIExecutionOptions()
    @State private var result: ChatAnalysisResult?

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
            .navigationTitle("AI 脉络总结 · \(chatTitle)")
            .platformInlineNavTitle()
            .toolbar {
                ToolbarItem(placement: .platformTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 540, minHeight: 580)
        #endif
    }

    // MARK: - Settings Tab

    private var settingsView: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Label("AI 脉络总结 (Memory-First)", systemImage: "sparkles")
                        .font(.headline)
                    Text("优先结合本会话已沉淀的长期记忆上下文与近期聊天记录，提炼核心总览、事件脉络与人物动态。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("当前已加载消息：\(messages.count) 条")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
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
                Button {
                    mainTab = .results
                    runAnalysis()
                } label: {
                    Label(result == nil ? "开始生成总结" : "重新生成总结", systemImage: "sparkles")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(aiService.isAnalyzing || messages.isEmpty)
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
    }

    // MARK: - Results Tab

    private var resultsView: some View {
        VStack(spacing: 0) {
            if let banner = aiService.activeModelBanner {
                ModelBannerView(banner: banner)
                    .padding(.horizontal)
                    .padding(.top, 8)
            }

            Group {
                if aiService.isAnalyzing {
                    VStack(spacing: 16) {
                        ProgressView()
                            .scaleEffect(1.2)
                        Text(aiService.analysisProgressText ?? "正在梳理「\(chatTitle)」的事件脉络与人物状态...")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error = aiService.lastError {
                    ContentUnavailableView {
                        Label("分析失败", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("重试") {
                            runAnalysis()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let result {
                    List {
                        Section("核心总览") {
                            Text(result.overallSummary)
                                .font(.body)
                                .textSelection(.enabled)
                        }

                        Section("事件脉络 (\(result.events.count))") {
                            if result.events.isEmpty {
                                Text("暂无需要特别关注的独立事件")
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(result.events) { event in
                                    VStack(alignment: .leading, spacing: 8) {
                                        HStack {
                                            Text(event.title)
                                                .font(.headline)
                                            Spacer()
                                            StatusBadge(status: event.status)
                                        }

                                        Text(event.summary)
                                            .font(.subheadline)
                                            .foregroundStyle(.primary)

                                        HStack(spacing: 12) {
                                            if !event.participants.isEmpty {
                                                Label(event.participants.joined(separator: ", "), systemImage: "person.2")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                            if let due = event.dueDate, !due.isEmpty {
                                                Label(due, systemImage: "calendar")
                                                    .font(.caption)
                                                    .foregroundStyle(.orange)
                                            }
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                        }

                        Section("群聊人物动态 (\(result.people.count))") {
                            if result.people.isEmpty {
                                Text("未提取到显著人物状态")
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(result.people) { person in
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack {
                                            Text(person.name)
                                                .font(.headline)
                                            if let uid = person.userId {
                                                Text("uid:\(uid)")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }

                                        Text(person.roleOrState)
                                            .font(.subheadline)
                                            .foregroundStyle(.blue)

                                        ForEach(person.keyContributions, id: \.self) { item in
                                            Text("• \(item)")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                        }
                    }
                } else {
                    ContentUnavailableView {
                        Label("尚未生成总结", systemImage: "sparkles")
                    } description: {
                        Text("请在「设置」Tab 选择多模态选项后开始生成总结。")
                    } actions: {
                        Button("立即生成") {
                            runAnalysis()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(messages.isEmpty)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func runAnalysis() {
        Task {
            result = await aiService.analyze(
                chatId: chatId,
                chatTitle: chatTitle,
                messages: messages,
                options: options,
                fileURLResolver: { telegram.localFileURL(for: $0) }
            )
        }
    }
}

private struct StatusBadge: View {
    let status: EventStatus

    private var color: Color {
        switch status {
        case .open: return .orange
        case .inProgress: return .blue
        case .blocked: return .red
        case .resolved: return .green
        }
    }

    var body: some View {
        Text(status.displayLabel)
            .font(.caption2.bold())
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
    }
}
