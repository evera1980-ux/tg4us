import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct ChatAnalysisSheet: View {
    @EnvironmentObject var telegram: TelegramService
    @EnvironmentObject var aiService: ChatAnalysisService
    @Environment(\.dismiss) private var dismiss

    let chatId: Int64
    let chatTitle: String
    let messages: [MessageItem]
    var lastReadInboxMessageId: Int64 = 0
    var autoStartUnread: Bool = false

    enum MainTab: String, CaseIterable, Identifiable {
        case settings = "设置"
        case results = "结果"
        var id: String { rawValue }
    }

    @State private var mainTab: MainTab = .settings
    @State private var selectedScope: ChatAnalysisScope = .recent150
    @State private var options = AIExecutionOptions()
    @State private var result: ChatAnalysisResult?
    @State private var activeScopeLabel: String = ChatAnalysisScope.recent150.rawValue
    @State private var activeCreatedAt: Foundation.Date?
    @State private var copiedFeedback = false
    @State private var hasInitialized = false

    private var unreadLoadedCount: Int {
        guard lastReadInboxMessageId > 0 else { return 0 }
        return messages.filter { $0.id > lastReadInboxMessageId }.count
    }

    private var savedSummaries: [ChatSummaryRecord] {
        aiService.summariesByChat[chatId] ?? []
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
            .navigationTitle("AI 总结 · \(chatTitle)")
            .platformInlineNavTitle()
            .toolbar {
                ToolbarItem(placement: .platformTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                guard !hasInitialized else { return }
                hasInitialized = true
                aiService.loadSummaries(forChatId: chatId)

                if autoStartUnread {
                    selectedScope = unreadLoadedCount > 0 ? .unread : .recent50
                    mainTab = .results
                    runAnalysis()
                } else {
                    if unreadLoadedCount > 0 {
                        selectedScope = .unread
                    }
                    if let latest = aiService.summariesByChat[chatId]?.first,
                       let decoded = latest.decodedResult() {
                        result = decoded
                        activeScopeLabel = latest.scopeLabel
                        activeCreatedAt = latest.createdAt
                    }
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
                    Label("AI 即时总结（简报模式）", systemImage: "sparkles")
                        .font(.headline)
                    Text("聚焦「未读消息」或指定时间范围，快速提炼当下聊天要点与行动项（如需长期跨天追踪与问答请使用「记忆沉淀」）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        Text("已加载：\(messages.count) 条")
                        if unreadLoadedCount > 0 {
                            Text("未读：\(unreadLoadedCount) 条")
                                .foregroundStyle(.blue)
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            Section("总结范围") {
                Picker("范围", selection: $selectedScope) {
                    ForEach(ChatAnalysisScope.allCases) { scope in
                        if scope == .unread && unreadLoadedCount > 0 {
                            Text("\(scope.rawValue) (\(unreadLoadedCount) 条)").tag(scope)
                        } else {
                            Text(scope.rawValue).tag(scope)
                        }
                    }
                }
                .pickerStyle(.menu)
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
                    Label(result == nil ? "开始生成总结" : "按当前范围重新总结", systemImage: "sparkles")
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

            if let currentResult = result, !aiService.isAnalyzing {
                resultHeaderBar(for: currentResult)
                Divider()
            }

            resultsBody
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private var resultsBody: some View {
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
        } else if let currentResult = result {
            resultListView(for: currentResult)
        } else {
            ContentUnavailableView {
                Label("尚未生成总结", systemImage: "sparkles")
            } description: {
                Text("请在「设置」Tab 选择范围与多模态选项后开始生成总结。")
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

    private func resultHeaderBar(for currentResult: ChatAnalysisResult) -> some View {
        HStack(spacing: 8) {
            Text(activeScopeLabel)
                .font(.caption2.bold())
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.accentColor.opacity(0.12), in: Capsule())
            if let createdAt = activeCreatedAt {
                Text(createdAt, format: .dateTime.month().day().hour().minute())
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                copyMarkdown(for: currentResult)
            } label: {
                Label(copiedFeedback ? "已复制" : "复制 Markdown", systemImage: copiedFeedback ? "checkmark" : "doc.on.doc")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                runAnalysis()
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
                    .font(.caption)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(messages.isEmpty)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private func resultListView(for currentResult: ChatAnalysisResult) -> some View {
        List {
            Section("核心总览") {
                Text(currentResult.overallSummary)
                    .font(.body)
                    .textSelection(.enabled)
            }

            Section("事件脉络 (\(currentResult.events.count))") {
                if currentResult.events.isEmpty {
                    Text("暂无需要特别关注的独立事件")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(currentResult.events) { event in
                        eventRow(event)
                    }
                }
            }

            Section("群聊人物动态 (\(currentResult.people.count))") {
                if currentResult.people.isEmpty {
                    Text("未提取到显著人物状态")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(currentResult.people) { person in
                        personRow(person)
                    }
                }
            }

            if !savedSummaries.isEmpty {
                historySummariesSection
            }
        }
    }

    private func eventRow(_ event: ExtractedEvent) -> some View {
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

            if let msgIds = event.sourceMessageIds, !msgIds.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(msgIds.prefix(5), id: \.self) { msgId in
                            Button {
                                telegram.jumpToMessage(chatId: chatId, messageId: msgId)
                                dismiss()
                            } label: {
                                Label("跳转 #\(String(msgId))", systemImage: "arrow.up.right.square")
                                    .font(.caption2)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func personRow(_ person: ExtractedPersonFact) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(person.name)
                    .font(.headline)
                if let uid = person.userId {
                    Text("uid:\(String(uid))")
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

    private var historySummariesSection: some View {
        Section {
            ForEach(savedSummaries) { item in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(item.scopeLabel)
                                .font(.caption2.bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondaryFill, in: Capsule())
                            Text(item.createdAt, format: .dateTime.month().day().hour().minute())
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if let decoded = item.decodedResult() {
                            Text(decoded.overallSummary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    Spacer()
                    if let id = item.id {
                        Button {
                            aiService.deleteSummary(id: id, chatId: chatId)
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    if let decoded = item.decodedResult() {
                        result = decoded
                        activeScopeLabel = item.scopeLabel
                        activeCreatedAt = item.createdAt
                    }
                }
            }
        } header: {
            HStack {
                Text("历史总结记录 (\(savedSummaries.count))")
                Spacer()
                Button("清空") {
                    aiService.clearSummaries(forChatId: chatId)
                }
                .font(.caption2)
                .foregroundStyle(.red)
            }
        }
    }

    private func runAnalysis() {
        let scopeToRun = selectedScope
        Task {
            if let generated = await aiService.analyze(
                chatId: chatId,
                chatTitle: chatTitle,
                messages: messages,
                scope: scopeToRun,
                lastReadInboxMessageId: lastReadInboxMessageId,
                options: options,
                fileURLResolver: { telegram.localFileURL(for: $0) }
            ) {
                result = generated
                activeScopeLabel = scopeToRun.rawValue
                activeCreatedAt = Foundation.Date()
            }
        }
    }

    private func copyMarkdown(for result: ChatAnalysisResult) {
        let md = aiService.markdownText(
            for: result,
            chatTitle: chatTitle,
            scopeLabel: activeScopeLabel,
            createdAt: activeCreatedAt
        )
        #if os(iOS)
        UIPasteboard.general.string = md
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(md, forType: .string)
        #endif
        copiedFeedback = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            copiedFeedback = false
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
