import SwiftUI

struct ChatListView: View {
    @EnvironmentObject var telegram: TelegramService

    @Binding var selectedChatId: Int64?
    let onOpenUtility: (TelegramUtilityDestination) -> Void

    @State private var selectedFilter: ChatKind?
    @State private var selectedFolderId: Int?
    @State private var searchText = ""
    @State private var globalMessageResults: [MessageItem] = []
    @State private var isSearchingGlobal = false

    private var filteredChats: [ChatSummary] {
        var base = selectedFilter == nil
            ? telegram.chats
            : telegram.chats.filter { $0.kind == selectedFilter }

        if let folderId = selectedFolderId {
            base = base.filter { $0.folderIds.contains(folderId) }
        }

        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return base }
        return base.filter {
            $0.title.localizedCaseInsensitiveContains(q) ||
            $0.lastMessagePreview.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Telegram-style Top Bar: Hamburger Menu + Rounded Search Pill
            HStack(spacing: 10) {
                Menu {
                    Button {
                        onOpenUtility(.memory)
                    } label: {
                        Label("AI Memory 看板", systemImage: "brain.head.profile")
                    }
                    Button {
                        onOpenUtility(.liveStream)
                    } label: {
                        Label("全量消息流", systemImage: "bolt.horizontal")
                    }
                    Button {
                        onOpenUtility(.aiSettings)
                    } label: {
                        Label("AI 模型设置", systemImage: "sparkles")
                    }
                    Divider()
                    Button(role: .destructive) {
                        telegram.logout()
                    } label: {
                        Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                } label: {
                    Image(systemName: "line.3.horizontal")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("搜索", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.subheadline)
                        .onSubmit {
                            hideKeyboard()
                        }
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.secondaryFill, in: Capsule())

                if telegram.isLoadingChats {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 12)
            #if os(macOS)
            .padding(.top, 30)
            .padding(.bottom, 8)
            #else
            .padding(.vertical, 10)
            #endif

            // Compact Folder / Type Filter Strip
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    filterPill(title: "全部", isSelected: selectedFilter == nil && selectedFolderId == nil) {
                        selectedFilter = nil
                        selectedFolderId = nil
                    }
                    ForEach(ChatKind.allCases, id: \.self) { kind in
                        filterPill(title: kind.rawValue, isSelected: selectedFilter == kind) {
                            selectedFilter = (selectedFilter == kind) ? nil : kind
                        }
                    }
                    ForEach(telegram.chatFolders) { folder in
                        filterPill(title: folder.title, isSelected: selectedFolderId == folder.id) {
                            if selectedFolderId == folder.id {
                                selectedFolderId = nil
                            } else {
                                selectedFolderId = folder.id
                                telegram.loadFolderChats(folderId: folder.id)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }

            Divider()

            List(selection: $selectedChatId) {
                ForEach(filteredChats) { chat in
                    let isSelected = selectedChatId == chat.id
                    Button {
                        selectedChatId = chat.id
                    } label: {
                        chatRow(chat: chat, isSelected: isSelected)
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                    .listRowBackground(isSelected ? TelegramTheme.brandBlue : Color.clear)
                    .tag(chat.id)
                    .contextMenu {
                        Button {
                            telegram.togglePinChat(chatId: chat.id)
                        } label: {
                            Label(chat.isPinned ? "取消置顶" : "置顶会话", systemImage: chat.isPinned ? "pin.slash" : "pin")
                        }
                        Button {
                            telegram.toggleMuteChat(chatId: chat.id)
                        } label: {
                            Label(chat.isMuted ? "开启通知" : "静音免打扰", systemImage: chat.isMuted ? "bell" : "bell.slash")
                        }
                    }
                }

                if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section("全局历史消息 (\(globalMessageResults.count))") {
                        if isSearchingGlobal {
                            ProgressView("搜索历史消息...")
                        } else if globalMessageResults.isEmpty {
                            Text("未找到匹配的历史消息")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(globalMessageResults) { msg in
                                Button {
                                    selectedChatId = msg.chatId
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack {
                                            Text(msg.chatTitle)
                                                .font(.caption.bold())
                                                .foregroundStyle(TelegramTheme.brandBlue)
                                            Spacer()
                                            Text(msg.date, style: .date)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        Text("\(msg.senderName): \(msg.displayBody)")
                                            .font(.caption)
                                            .lineLimit(2)
                                    }
                                    .padding(.vertical, 2)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .platformScrollDismissesKeyboard()
            .platformKeyboardDoneToolbar()
        }
        .task(id: searchText) {
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard q.count >= 2 else {
                globalMessageResults = []
                return
            }
            isSearchingGlobal = true
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            globalMessageResults = await telegram.searchGlobalMessages(query: q, limit: 25)
            isSearchingGlobal = false
        }
        #if os(macOS)
        .ignoresSafeArea(.container, edges: .top)
        .toolbar(removing: .sidebarToggle)
        #endif
    }

    private func chatRow(chat: ChatSummary, isSelected: Bool) -> some View {
        HStack(spacing: 10) {
            AvatarView(
                fileId: chat.avatarFileId,
                title: chat.title,
                peerId: chat.id,
                size: 46
            )

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    if chat.kind == .group {
                        Image(systemName: "person.2.fill")
                            .font(.caption2)
                            .foregroundStyle(isSelected ? .white.opacity(0.9) : .secondary)
                    } else if chat.kind == .channel {
                        Image(systemName: "megaphone.fill")
                            .font(.caption2)
                            .foregroundStyle(isSelected ? .white.opacity(0.9) : .purple)
                    }
                    Text(chat.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isSelected ? .white : .primary)
                        .lineLimit(1)

                    Spacer()

                    if let date = chat.lastMessageDate {
                        Text(formatShortDate(date))
                            .font(.caption2)
                            .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)
                    }
                }

                HStack(spacing: 6) {
                    if !chat.draftText.isEmpty {
                        Text("草稿: \(chat.draftText)")
                            .font(.system(size: 13))
                            .foregroundStyle(isSelected ? .white : .red)
                            .lineLimit(1)
                    } else {
                        Text(chat.lastMessagePreview.isEmpty ? "暂无消息" : chat.lastMessagePreview)
                            .font(.system(size: 13))
                            .foregroundStyle(isSelected ? .white.opacity(0.9) : .secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    if chat.unreadCount > 0 {
                        Text("\(chat.unreadCount)")
                            .font(.caption2.bold())
                            .foregroundStyle(isSelected ? TelegramTheme.brandBlue : .white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                isSelected ? Color.white : (chat.isMuted ? Color.secondary.opacity(0.6) : TelegramTheme.brandBlue),
                                in: Capsule()
                            )
                    } else if chat.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)
                    } else if chat.isMuted {
                        Image(systemName: "bell.slash.fill")
                            .font(.caption2)
                            .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
    }

    private func filterPill(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(isSelected ? TelegramTheme.brandBlue : Color.secondaryFill, in: Capsule())
                .foregroundStyle(isSelected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private func formatShortDate(_ date: Foundation.Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            let df = DateFormatter()
            df.dateFormat = "HH:mm"
            return df.string(from: date)
        } else {
            let df = DateFormatter()
            df.dateFormat = "yyyy/MM/dd"
            return df.string(from: date)
        }
    }

    private func badgeColor(for kind: ChatKind) -> Color {
        switch kind {
        case .privateChat: return .green
        case .group: return TelegramTheme.brandBlue
        case .channel: return .purple
        }
    }

    private func iconName(for kind: ChatKind) -> String {
        switch kind {
        case .privateChat: return "person.fill"
        case .group: return "person.3.fill"
        case .channel: return "megaphone.fill"
        }
    }
}
