import SwiftUI

struct MemoryDashboardView: View {
    @EnvironmentObject var telegram: TelegramService
    @EnvironmentObject var memory: MemoryService
    @EnvironmentObject var aiService: ChatAnalysisService

    enum Segment: String, CaseIterable {
        case events = "事件看板"
        case people = "人物档案"
        case ask = "助理问答"
    }

    @State private var selectedSegment: Segment = .events
    @State private var statusFilter: MemoryEventStatus?
    @State private var questionText = ""
    @State private var assistantAnswer: String?

    private var filteredEvents: [EventRecord] {
        guard let statusFilter else { return memory.events }
        return memory.events.filter { $0.status == statusFilter }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("视图", selection: $selectedSegment) {
                    ForEach(Segment.allCases, id: \.self) { seg in
                        Text(seg.rawValue).tag(seg)
                    }
                }
                .pickerStyle(.segmented)
                .padding()

                switch selectedSegment {
                case .events:
                    eventsView
                case .people:
                    peopleView
                case .ask:
                    askView
                }
            }
            .navigationTitle("AI Memory")
            .toolbar {
                ToolbarItem(placement: .platformTrailing) {
                    Button {
                        memory.reloadAll()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .platformScrollDismissesKeyboard()
            .platformKeyboardDoneToolbar()
        }
    }

    private var eventsView: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    FilterChip(title: "全部 (\(memory.events.count))", isSelected: statusFilter == nil) {
                        statusFilter = nil
                    }
                    ForEach([MemoryEventStatus.open, .inProgress, .blocked, .resolved], id: \.self) { status in
                        let count = memory.events.filter { $0.status == status }.count
                        FilterChip(title: "\(status.displayLabel) (\(count))", isSelected: statusFilter == status) {
                            statusFilter = status
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 8)
            }

            if filteredEvents.isEmpty {
                ContentUnavailableView(
                    "暂无事件记忆",
                    systemImage: "tray",
                    description: Text("进入任意工作群聊，点击右上角「记忆」按钮同步后，提炼出的工作事项会出现在这里。")
                )
            } else {
                List(filteredEvents) { ev in
                    NavigationLink(destination: EventDetailView(eventId: ev.eventId)) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                if let ref = ev.externalRef {
                                    Text(ref)
                                        .font(.caption2.bold())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.purple.opacity(0.15), in: Capsule())
                                        .foregroundStyle(.purple)
                                }
                                Text(ev.title)
                                    .font(.headline)
                                Spacer()
                                MemoryStatusBadge(status: ev.status)
                            }

                            Text(ev.summary)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)

                            HStack(spacing: 12) {
                                Label(ev.primaryChatTitle, systemImage: "bubble.left.and.bubble.right")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                if let due = ev.dueDate, !due.isEmpty {
                                    Label(due, systemImage: "calendar")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    private var peopleView: some View {
        Group {
            if memory.people.isEmpty {
                ContentUnavailableView(
                    "暂无人物档案",
                    systemImage: "person.2",
                    description: Text("同步工作群记忆后，系统会自动为每位群成员建立独立档案与履约统计。")
                )
            } else {
                List(memory.people) { item in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(item.person.displayName)
                                .font(.headline)
                            Text("uid:\(item.person.userId)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if !item.person.roleTags.isEmpty {
                                Text(item.person.roleTags)
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.blue.opacity(0.12), in: Capsule())
                            }
                        }

                        if !item.person.traitsSummary.isEmpty {
                            Text(item.person.traitsSummary)
                                .font(.caption)
                                .foregroundStyle(.blue)
                        }

                        HStack(spacing: 12) {
                            Label("活跃 \(item.activeTaskCount)", systemImage: "bolt")
                                .font(.caption)
                                .foregroundStyle(.orange)
                            Label("完成 \(item.completedTaskCount)", systemImage: "checkmark.circle")
                                .font(.caption)
                                .foregroundStyle(.green)
                            Label("延期 \(item.delayedTaskCount)", systemImage: "clock.badge.exclamationmark")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }

                        ForEach(Array(item.recentCommitments.prefix(3).enumerated()), id: \.offset) { _, c in
                            Text("• [\(c.eventTitle)] \(c.role.displayLabel)：\(c.commitment) (\(c.outcome.displayLabel))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.plain)
            }
        }
    }

    private var askView: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                TextField("问助理：例如“现在有哪些卡住的事？”", text: $questionText)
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
                            question: q,
                            chatId: nil,
                            chatTitle: "全局",
                            config: aiService.config,
                            rawMessageSearcher: { query in
                                await telegram.searchGlobalMessages(query: query, limit: 8)
                            }
                        )
                    }
                } label: {
                    if memory.isAnswering {
                        ProgressView()
                    } else {
                        Image(systemName: "paperplane.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(memory.isAnswering || questionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal)

            if let banner = memory.activeModelBanner, banner.taskName == AITaskKind.assistantQA.rawValue {
                ModelBannerView(banner: banner)
                    .padding(.horizontal)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let assistantAnswer {
                        Text(assistantAnswer)
                            .font(.body)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(Color.secondaryFill, in: RoundedRectangle(cornerRadius: 10))
                            .textSelection(.enabled)
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("你可以这样问：")
                                .font(.subheadline.bold())
                                .foregroundStyle(.secondary)
                            ForEach([
                                "现在有哪些待处理或已阻塞的工作事项？",
                                "帮我总结一下最近大家各自负责的任务和负载情况",
                                "之前提到的部署或上线时间安排是什么？"
                            ], id: \.self) { sample in
                                Button(sample) {
                                    questionText = sample
                                }
                                .font(.caption)
                                .buttonStyle(.bordered)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if !memory.qaHistory.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("问答历史 (\(memory.qaHistory.count))")
                                    .font(.caption.bold())
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("清空历史", role: .destructive) {
                                    memory.clearQAHistory()
                                }
                                .font(.caption)
                                .buttonStyle(.plain)
                                .foregroundStyle(.red)
                            }

                            ForEach(memory.qaHistory) { item in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        if !item.chatTitle.isEmpty {
                                            Text(item.chatTitle)
                                                .font(.caption2.bold())
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                                        }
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
        }
    }
}

struct EventDetailView: View {
    @EnvironmentObject var telegram: TelegramService
    @EnvironmentObject var memory: MemoryService
    @Environment(\.dismiss) private var dismiss
    let eventId: String

    var body: some View {
        Group {
            if let detail = memory.fetchDetail(for: eventId) {
                List {
                    Section("事件概况") {
                        HStack {
                            if let ref = detail.event.externalRef {
                                Text(ref)
                                    .font(.caption.bold())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.purple.opacity(0.15), in: Capsule())
                                    .foregroundStyle(.purple)
                            }
                            Text(detail.event.title)
                                .font(.headline)
                            Spacer()
                            MemoryStatusBadge(status: detail.event.status)
                        }
                        Text(detail.event.summary)
                            .font(.body)
                        if let due = detail.event.dueDate {
                            Label("截止时间：\(due)", systemImage: "calendar")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        Label("来源会话：\(detail.event.primaryChatTitle)", systemImage: "bubble.left.and.bubble.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Section("参与人与任务承诺 (\(detail.participants.count))") {
                        if detail.participants.isEmpty {
                            Text("暂无具体分工记录")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(detail.participants, id: \.participant.userId) { pair in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(pair.person?.displayName ?? "User \(pair.participant.userId)")
                                            .font(.subheadline.bold())
                                        Text(pair.participant.role.displayLabel)
                                            .font(.caption2)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.blue.opacity(0.12), in: Capsule())
                                        Spacer()
                                        Text(pair.participant.outcome.displayLabel)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(pair.participant.commitment)
                                        .font(.caption)
                                    if let promised = pair.participant.promisedDueDate {
                                        Text("承诺时间：\(promised)")
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    }
                                }
                            }
                        }
                    }

                    Section("演进时间线 (\(detail.timeline.count))") {
                        ForEach(detail.timeline) { node in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(node.actorName)
                                        .font(.caption.bold())
                                        .foregroundStyle(.blue)
                                    Spacer()
                                    Text(node.occurredAt, style: .date)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    if detail.event.primaryChatId != 0 {
                                        Button {
                                            telegram.jumpToMessage(chatId: detail.event.primaryChatId, messageId: node.sourceMsgId)
                                            dismiss()
                                        } label: {
                                            Label("msg:\(node.sourceMsgId)", systemImage: "arrow.up.right.square")
                                                .font(.caption2)
                                                .foregroundStyle(Color.accentColor)
                                        }
                                        .buttonStyle(.plain)
                                    } else {
                                        Text("msg:\(node.sourceMsgId)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Text(node.actionNote)
                                    .font(.subheadline)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            } else {
                ContentUnavailableView("事件不存在", systemImage: "questionmark.circle")
            }
        }
        .navigationTitle("事件详情")
        .platformInlineNavTitle()
    }
}

private struct FilterChip: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(isSelected ? Color.accentColor : Color.secondaryFill, in: Capsule())
                .foregroundStyle(isSelected ? .white : .primary)
        }
    }
}

private struct MemoryStatusBadge: View {
    let status: MemoryEventStatus

    private var color: Color {
        switch status {
        case .open: return .orange
        case .inProgress: return .blue
        case .blocked: return .red
        case .resolved: return .green
        case .archived: return .gray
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
