import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct ChatDetailView: View {
    @EnvironmentObject var telegram: TelegramService
    @EnvironmentObject var aiService: ChatAnalysisService
    @EnvironmentObject var memory: MemoryService
    @ObservedObject private var translator = TranslationService.shared
    let chat: ChatSummary

    enum ActiveSheet: Identifiable {
        case memoryHub
        case analysis(Bool)
        case exportChat
        case forwardMessage(MessageItem)
        case chatInfo
        case messageViewers(MessageItem)

        var id: String {
            switch self {
            case .memoryHub: return "memoryHub"
            case .analysis(let autoUnread): return "analysis_\(autoUnread)"
            case .exportChat: return "exportChat"
            case .forwardMessage(let msg): return "forward_\(msg.id)"
            case .chatInfo: return "chatInfo"
            case .messageViewers(let msg): return "viewers_\(msg.id)"
            }
        }
    }

    @State private var draft = ""
    @State private var activeSheet: ActiveSheet?
    @State private var replyingToMessage: MessageItem?
    @State private var editingMessage: MessageItem?
    @State private var selectedTopicId: Int?
    @State private var inChatSearchText = ""
    @State private var showInChatSearch = false
    @State private var hasRestoredInitialScroll = false
    @State private var hasSettledInitialScroll = false
    @State private var isNearBottom = true
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var highlightedMessageId: Int64?
    @State private var allowOlderAutoPagination = false
    @State private var lastOlderPageLoadAt: Foundation.Date = .distantPast
    @State private var showUnreadSummaryBanner = true

    private var liveChat: ChatSummary {
        telegram.chats.first(where: { $0.id == chat.id }) ?? chat
    }

    private var allMessages: [MessageItem] {
        telegram.messagesByChat[chat.id] ?? []
    }

    private var forumTopics: [ForumTopicItem] {
        telegram.forumTopicsByChat[chat.id] ?? []
    }

    private var visibleMessages: [MessageItem] {
        var base = allMessages
        if let selectedTopicId {
            base = base.filter { $0.forumTopicId == selectedTopicId }
        }
        let q = inChatSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard showInChatSearch, !q.isEmpty else { return base }
        return base.filter {
            $0.text.localizedCaseInsensitiveContains(q) ||
            $0.senderName.localizedCaseInsensitiveContains(q)
        }
    }

    private var isLoadingHistory: Bool {
        telegram.loadingHistoryChatIds.contains(chat.id)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Telegram-style Chat Header Bar
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(chat.title)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                    Text(isLoadingHistory ? "正在同步历史消息（已加载 \(allMessages.count) 条）..." : "\(chat.kind.rawValue) · \(allMessages.count) 条消息")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                HStack(spacing: 14) {
                    Button {
                        withAnimation { showInChatSearch.toggle() }
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(showInChatSearch ? TelegramTheme.brandBlue : .secondary)
                    }
                    .buttonStyle(.plain)

                    Button {
                        activeSheet = .memoryHub
                    } label: {
                        if memory.isSyncing {
                            if memory.isPaused {
                                Image(systemName: "pause.circle.fill")
                                    .foregroundStyle(.orange)
                            } else {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        } else {
                            Image(systemName: memory.enabledChatIds.contains(chat.id) ? "brain.fill" : "brain")
                                .foregroundStyle(memory.enabledChatIds.contains(chat.id) ? TelegramTheme.brandBlue : .secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(allMessages.isEmpty && !memory.isSyncing)

                    Button {
                        activeSheet = .analysis(false)
                    } label: {
                        Image(systemName: "sparkles")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(allMessages.isEmpty)

                    Button {
                        activeSheet = .exportChat
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(allMessages.isEmpty)

                    Button {
                        activeSheet = .chatInfo
                    } label: {
                        Image(systemName: "sidebar.right")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .font(.system(size: 15))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.bar)

            Divider()

            if showUnreadSummaryBanner && liveChat.unreadCount >= 15 {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.caption)
                        .foregroundStyle(TelegramTheme.brandBlue)
                    Text("当前有 \(liveChat.unreadCount) 条未读消息")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("一键总结未读") {
                        showUnreadSummaryBanner = false
                        activeSheet = .analysis(true)
                    }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)

                    Button {
                        withAnimation { showUnreadSummaryBanner = false }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(.bar)

                Divider()
            }

            if memory.isSyncing {
                Button {
                    activeSheet = .memoryHub
                } label: {
                    VStack(spacing: 4) {
                        if let banner = memory.activeModelBanner {
                            ModelBannerView(banner: banner)
                        }
                        HStack(spacing: 6) {
                            if let progress = memory.syncProgressText {
                                Text(progress)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Text("点击管理/暂停")
                                .font(.caption2.bold())
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
            }

            if !forumTopics.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Button {
                            selectedTopicId = nil
                        } label: {
                            Text("全部话题")
                                .font(.caption)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(selectedTopicId == nil ? Color.accentColor : Color.secondaryFill, in: Capsule())
                                .foregroundStyle(selectedTopicId == nil ? .white : .primary)
                        }
                        .buttonStyle(.plain)

                        ForEach(forumTopics) { topic in
                            Button {
                                selectedTopicId = topic.id
                            } label: {
                                Text(topic.name)
                                    .font(.caption)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(selectedTopicId == topic.id ? Color.accentColor : Color.secondaryFill, in: Capsule())
                                    .foregroundStyle(selectedTopicId == topic.id ? .white : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 6)
                }
            }

            if showInChatSearch {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索当前会话消息...", text: $inChatSearchText)
                        .textFieldStyle(.plain)
                        .onSubmit {
                            hideKeyboard()
                        }
                    if !inChatSearchText.isEmpty {
                        Button {
                            inChatSearchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    Button("关闭") {
                        hideKeyboard()
                        showInChatSearch = false
                        inChatSearchText = ""
                    }
                    .font(.caption)
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(Color.secondaryFill)
            }

            ScrollViewReader { proxy in
                ZStack(alignment: .bottomTrailing) {
                    TelegramTheme.chatWallpaper
                        .ignoresSafeArea()

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            if isLoadingHistory {
                                HStack(spacing: 8) {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("正在加载历史消息...")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                            } else if !telegram.exhaustedHistoryChatIds.contains(chat.id), !allMessages.isEmpty {
                                Button {
                                    lastOlderPageLoadAt = Foundation.Date()
                                    telegram.loadOlderHistoryPage(for: chat.id)
                                } label: {
                                    Text("加载更早消息")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 4)
                                        .background(Color.secondaryFill, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                                .onAppear {
                                    guard hasRestoredInitialScroll,
                                          allowOlderAutoPagination,
                                          Foundation.Date().timeIntervalSince(lastOlderPageLoadAt) >= 0.8 else { return }
                                    lastOlderPageLoadAt = Foundation.Date()
                                    telegram.loadOlderHistoryPage(for: chat.id)
                                }
                            }

                            ForEach(visibleMessages) { msg in
                                let replyPreview = msg.replyToMessageId.flatMap { rid in
                                    allMessages.first(where: { $0.id == rid })
                                }
                                MessageBubble(
                                    message: msg,
                                    replyPreview: replyPreview,
                                    isChannel: chat.kind == .channel,
                                    showSenderAvatar: chat.kind == .group,
                                    isRead: msg.id <= liveChat.lastReadOutboxMessageId,
                                    translatedText: translator.translatedText(for: msg),
                                    isTranslating: translator.isTranslating(msg),
                                    translationError: translator.errorText(for: msg),
                                    targetLanguageLabel: translator.targetLanguage.rawValue,
                                    hasCachedTranslation: translator.hasCachedTranslation(for: msg),
                                    onTranslate: {
                                        translator.toggleOrTranslate(message: msg, config: aiService.config)
                                    },
                                    onSelectLanguage: { lang in
                                        translator.setTargetLanguage(lang, forChatId: chat.id)
                                    },
                                    onShowViewers: {
                                        activeSheet = .messageViewers(msg)
                                    },
                                    onScrollToMessage: { targetId in
                                        withAnimation {
                                            proxy.scrollTo(targetId, anchor: .center)
                                        }
                                    },
                                    onReply: { replyingToMessage = msg; editingMessage = nil },
                                    onEdit: {
                                        editingMessage = msg
                                        replyingToMessage = nil
                                        draft = msg.text
                                    },
                                    onForward: { activeSheet = .forwardMessage(msg) },
                                    onDelete: { telegram.deleteMessage(chatId: chat.id, messageId: msg.id, revoke: true) },
                                    onReaction: { emoji in telegram.addReaction(emoji: emoji, to: msg.id, in: chat.id) },
                                    onBotCallback: { data in telegram.triggerBotCallback(chatId: chat.id, messageId: msg.id, data: data) }
                                )
                                .id(msg.id)
                                .overlay {
                                    if highlightedMessageId == msg.id {
                                        RoundedRectangle(cornerRadius: 12)
                                            .stroke(TelegramTheme.brandBlue, lineWidth: 2)
                                            .padding(.horizontal, 2)
                                    }
                                }
                                .onAppear {
                                    if hasSettledInitialScroll {
                                        telegram.saveLastViewedMessageId(msg.id, for: chat.id)
                                        if msg.id > chat.lastReadInboxMessageId {
                                            telegram.markMessagesAsRead(chatId: chat.id, messageIds: [msg.id])
                                        }
                                    }
                                    isNearBottom = (msg.id == visibleMessages.last?.id)
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                    .defaultScrollAnchor(.bottom)
                    .platformScrollDismissesKeyboard()
                    .onTapGesture {
                        hideKeyboard()
                    }
                    .onAppear {
                        restoreScrollPosition(proxy: proxy)
                        handleJumpIfNeeded(proxy: proxy)
                    }
                    .onChange(of: visibleMessages.count) { _, _ in
                        if !hasRestoredInitialScroll {
                            restoreScrollPosition(proxy: proxy)
                        } else if !hasSettledInitialScroll,
                                  let saved = telegram.restoreLastViewedMessageId(for: chat.id),
                                  visibleMessages.contains(where: { $0.id == saved }) {
                            restoreScrollPosition(proxy: proxy, force: true)
                        }
                    }
                    .onChange(of: telegram.pendingJumpTarget) { _, _ in
                        handleJumpIfNeeded(proxy: proxy)
                    }
                    .onChange(of: allMessages.last?.id) { _, newId in
                        if let newId, isNearBottom {
                            telegram.markMessagesAsRead(chatId: chat.id, messageIds: [newId])
                            withAnimation {
                                proxy.scrollTo(newId, anchor: .bottom)
                            }
                        }
                    }

                    if let lastId = visibleMessages.last?.id {
                        Button {
                            withAnimation {
                                proxy.scrollTo(lastId, anchor: .bottom)
                            }
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 36, height: 36)
                                .background(Color.white.opacity(0.92), in: Circle())
                                .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                        }
                        .buttonStyle(.plain)
                        .padding(14)
                    }
                }
            }

            Divider()

            if chat.kind == .channel && !chat.canSendMessages {
                HStack(spacing: 6) {
                    Image(systemName: "megaphone.fill")
                        .foregroundStyle(.purple)
                    Text("频道广播模式（仅订阅接收）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(.bar)
            } else {
                VStack(spacing: 0) {
                    if let replyMsg = replyingToMessage {
                        inputContextBar(
                            icon: "arrowshape.turn.up.left.fill",
                            title: "回复 \(replyMsg.senderName)",
                            subtitle: replyMsg.displayBody
                        ) {
                            replyingToMessage = nil
                        }
                    } else if let editMsg = editingMessage {
                        inputContextBar(
                            icon: "pencil",
                            title: "正在编辑消息",
                            subtitle: editMsg.displayBody
                        ) {
                            editingMessage = nil
                            draft = ""
                        }
                    }

                    HStack(spacing: 10) {
                        Menu {
                            Button {
                                showPhotoPicker = true
                            } label: {
                                Label("发送图片", systemImage: "photo")
                            }
                            Button {
                                showFileImporter = true
                            } label: {
                                Label("发送文件", systemImage: "doc")
                            }
                        } label: {
                            Image(systemName: "paperclip")
                                .font(.system(size: 18))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)

                        TextField("输入消息...", text: $draft, axis: .vertical)
                            .lineLimit(1...5)
                            .textFieldStyle(.plain)
                            .padding(.vertical, 4)

                        Button {
                            let text = draft
                            draft = ""
                            if let editMsg = editingMessage {
                                editingMessage = nil
                                telegram.editMessage(chatId: chat.id, messageId: editMsg.id, newText: text)
                            } else {
                                let replyId = replyingToMessage?.id
                                replyingToMessage = nil
                                telegram.sendTextMessage(text, to: chat.id, replyToMessageId: replyId, forumTopicId: selectedTopicId)
                                telegram.saveDraft("", for: chat.id)
                            }
                        } label: {
                            Image(systemName: editingMessage != nil ? "checkmark.circle.fill" : "paperplane.fill")
                                .font(.system(size: 18))
                                .foregroundStyle(
                                    draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    ? Color.secondary.opacity(0.5)
                                    : TelegramTheme.brandBlue
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.bar)
                }
            }
        }
        #if os(iOS)
        .navigationTitle(chat.title)
        .navigationBarTitleDisplayMode(.inline)
        .platformKeyboardDoneToolbar()
        #elseif os(macOS)
        .ignoresSafeArea(.container, edges: .top)
        #endif
        .photosPicker(isPresented: $showPhotoPicker, selection: $selectedPhotoItem, matching: .images)
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            selectedPhotoItem = nil
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("tg4us_upload_\(UUID().uuidString).jpg")
                    try? data.write(to: tempURL)
                    let replyId = replyingToMessage?.id
                    replyingToMessage = nil
                    telegram.sendPhoto(fileURL: tempURL, to: chat.id, replyToMessageId: replyId)
                }
            }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result {
                let needsStop = url.startAccessingSecurityScopedResource()
                defer { if needsStop { url.stopAccessingSecurityScopedResource() } }
                let destURL = FileManager.default.temporaryDirectory.appendingPathComponent(url.lastPathComponent)
                try? FileManager.default.removeItem(at: destURL)
                try? FileManager.default.copyItem(at: url, to: destURL)
                let replyId = replyingToMessage?.id
                replyingToMessage = nil
                telegram.sendDocument(fileURL: destURL, to: chat.id, replyToMessageId: replyId)
            }
        }
        .alert("记忆同步", isPresented: Binding(
            get: { memory.lastStatusMessage != nil },
            set: { if !$0 { memory.lastStatusMessage = nil } }
        )) {
            Button("好", role: .cancel) { memory.lastStatusMessage = nil }
        } message: {
            Text(memory.lastStatusMessage ?? "")
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .memoryHub:
                MemoryHubSheet(
                    chatId: chat.id,
                    chatTitle: chat.title,
                    messages: allMessages,
                    fileURLResolver: { telegram.localFileURL(for: $0) }
                )
            case .analysis(let autoStartUnread):
                ChatAnalysisSheet(
                    chatId: chat.id,
                    chatTitle: chat.title,
                    messages: allMessages,
                    lastReadInboxMessageId: liveChat.lastReadInboxMessageId,
                    autoStartUnread: autoStartUnread
                )
            case .exportChat:
                ChatExportSheet(chatId: chat.id, chatTitle: chat.title)
            case .forwardMessage(let msg):
                ForwardChatPickerSheet(chats: telegram.chats) { targetChatId in
                    telegram.forwardMessages(fromChatId: chat.id, messageIds: [msg.id], toChatId: targetChatId)
                }
            case .chatInfo:
                ChatInfoSheet(chat: chat, messages: allMessages)
            case .messageViewers(let msg):
                MessageViewersSheet(chatId: chat.id, message: msg)
            }
        }
        .onAppear {
            if draft.isEmpty && !chat.draftText.isEmpty {
                draft = chat.draftText
            }
            telegram.ensureInitialHistoryLoaded(for: chat.id)
            if chat.kind == .group {
                telegram.fetchForumTopics(for: chat.id)
            }
            translator.loadCachedTranslations(forChatId: chat.id)
        }
        .onDisappear {
            if editingMessage == nil {
                telegram.saveDraft(draft, for: chat.id)
            }
        }
    }

    private func handleJumpIfNeeded(proxy: ScrollViewProxy) {
        guard let target = telegram.pendingJumpTarget, target.chatId == chat.id else { return }
        activeSheet = nil
        selectedTopicId = nil
        hasRestoredInitialScroll = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            withAnimation {
                proxy.scrollTo(target.messageId, anchor: .center)
            }
            highlightedMessageId = target.messageId
            telegram.pendingJumpTarget = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                if highlightedMessageId == target.messageId {
                    withAnimation {
                        highlightedMessageId = nil
                    }
                }
            }
        }
    }

    private func restoreScrollPosition(proxy: ScrollViewProxy, force: Bool = false) {
        guard (force || !hasRestoredInitialScroll), !visibleMessages.isEmpty else { return }
        hasRestoredInitialScroll = true

        let targetId: Int64?
        if let saved = telegram.restoreLastViewedMessageId(for: chat.id),
           visibleMessages.contains(where: { $0.id == saved }) {
            targetId = saved
        } else if chat.lastReadInboxMessageId > 0,
                  let firstUnread = visibleMessages.first(where: { $0.id > chat.lastReadInboxMessageId }) {
            targetId = firstUnread.id
        } else {
            targetId = visibleMessages.last?.id
        }

        if let targetId {
            let anchor: UnitPoint = (targetId == visibleMessages.last?.id) ? .bottom : .center
            DispatchQueue.main.async {
                proxy.scrollTo(targetId, anchor: anchor)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    proxy.scrollTo(targetId, anchor: anchor)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    hasSettledInitialScroll = true
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    allowOlderAutoPagination = true
                }
            }
        } else {
            hasSettledInitialScroll = true
            allowOlderAutoPagination = true
        }
    }

    private func inputContextBar(icon: String, title: String, subtitle: String, onCancel: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.bold())
                    .foregroundStyle(Color.accentColor)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button(action: onCancel) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
        .background(Color.secondaryFill)
    }
}

private struct ForwardChatPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let chats: [ChatSummary]
    let onSelect: (Int64) -> Void

    @State private var query = ""

    private var filtered: [ChatSummary] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return chats }
        return chats.filter { $0.title.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        NavigationStack {
            List(filtered) { chat in
                Button {
                    onSelect(chat.id)
                    dismiss()
                } label: {
                    HStack {
                        Text(chat.title)
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(chat.kind.rawValue)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("转发到...")
            .platformInlineNavTitle()
            .searchable(text: $query, prompt: "搜索目标会话")
            .toolbar {
                ToolbarItem(placement: .platformLeading) {
                    Button("取消") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 460)
        #endif
    }
}

private struct ChatInfoSheet: View {
    @EnvironmentObject var telegram: TelegramService
    @Environment(\.dismiss) private var dismiss
    let chat: ChatSummary
    let messages: [MessageItem]

    private var photoCount: Int { messages.filter { $0.media?.kind == .photo }.count }
    private var docCount: Int { messages.filter { $0.media?.kind == .document }.count }
    private var videoCount: Int { messages.filter { $0.media?.kind == .video }.count }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        AvatarView(
                            fileId: chat.avatarFileId,
                            title: chat.title,
                            peerId: chat.id,
                            size: 56
                        )
                        VStack(alignment: .leading, spacing: 4) {
                            Text(chat.title)
                                .font(.title3.bold())
                            Text("\(chat.kind.rawValue) · ID: \(chat.id)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("快捷管理") {
                    Toggle("置顶此会话", isOn: Binding(
                        get: { chat.isPinned },
                        set: { _ in telegram.togglePinChat(chatId: chat.id) }
                    ))
                    Toggle("静音免打扰", isOn: Binding(
                        get: { chat.isMuted },
                        set: { _ in telegram.toggleMuteChat(chatId: chat.id) }
                    ))
                }

                Section("已加载共享媒体统计") {
                    LabeledContent("图片", value: "\(photoCount) 张")
                    LabeledContent("视频", value: "\(videoCount) 段")
                    LabeledContent("文件 / 文档", value: "\(docCount) 份")
                }
            }
            .navigationTitle("会话资料")
            .platformInlineNavTitle()
            .toolbar {
                ToolbarItem(placement: .platformTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 440)
        #endif
    }
}

private struct MessageBubble: View {
    @Environment(\.openURL) private var openURL
    let message: MessageItem
    let replyPreview: MessageItem?
    let isChannel: Bool
    let showSenderAvatar: Bool
    let isRead: Bool
    let translatedText: String?
    let isTranslating: Bool
    let translationError: String?
    let targetLanguageLabel: String
    let hasCachedTranslation: Bool
    let onTranslate: () -> Void
    let onSelectLanguage: (TranslationTargetLanguage) -> Void
    let onShowViewers: () -> Void
    let onScrollToMessage: (Int64) -> Void
    let onReply: () -> Void
    let onEdit: () -> Void
    let onForward: () -> Void
    let onDelete: () -> Void
    let onReaction: (String) -> Void
    let onBotCallback: (Data) -> Void

    @State private var isExpanded = false

    private var collapsibleBotHeader: String? {
        MurmurPMParser.collapsibleHeader(for: message)
    }

    private var isBorderlessPhoto: Bool {
        message.media?.kind == .photo &&
        message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        replyPreview == nil &&
        message.inlineButtons.isEmpty &&
        message.reactions.isEmpty &&
        translatedText == nil &&
        !isTranslating &&
        translationError == nil
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            if message.isOutgoing && !isChannel { Spacer(minLength: 48) }

            if showSenderAvatar && !message.isOutgoing {
                AvatarView(
                    fileId: message.senderAvatarFileId,
                    title: message.senderName,
                    peerId: message.senderUserId ?? message.chatId,
                    size: 28
                )
            }

            VStack(alignment: .leading, spacing: 6) {
                if !message.isOutgoing || isChannel {
                    Text(message.senderName)
                        .font(.caption.bold())
                        .foregroundStyle(isChannel ? .purple : .blue)
                }

                if let replyPreview {
                    Button {
                        onScrollToMessage(replyPreview.id)
                    } label: {
                        HStack(spacing: 6) {
                            Rectangle()
                                .fill(Color.accentColor)
                                .frame(width: 2)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(replyPreview.senderName)
                                    .font(.caption2.bold())
                                    .foregroundStyle(Color.accentColor)
                                Text(replyPreview.displayBody)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                }

                if let media = message.media {
                    MessageMediaView(media: media)
                }

                if let botHeader = collapsibleBotHeader {
                    VStack(alignment: .leading, spacing: 6) {
                        Button {
                            withAnimation { isExpanded.toggle() }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "checklist")
                                    .foregroundStyle(.purple)
                                Text(botHeader)
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                Spacer()
                                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)

                        if isExpanded {
                            Divider()
                            LinkedMessageText(text: message.displayBody, font: .caption)
                        }
                    }
                } else if !message.text.isEmpty || message.media == nil {
                    LinkedMessageText(text: message.displayBody, font: .body)
                }

                if isTranslating {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.mini)
                        Text("正在翻译...")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 2)
                } else if let translatedText {
                    Divider()
                    VStack(alignment: .leading, spacing: 3) {
                        Label("译文 · \(targetLanguageLabel)", systemImage: "translate")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        LinkedMessageText(text: translatedText, font: .subheadline)
                    }
                    .padding(.top, 2)
                } else if let translationError {
                    Text("翻译失败：\(translationError)")
                        .font(.caption2)
                        .foregroundStyle(.red)
                }

                if !message.reactions.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(message.reactions, id: \.self) { reaction in
                            Text(reaction)
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                        }
                    }
                }

                if !message.inlineButtons.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(Array(message.inlineButtons.enumerated()), id: \.offset) { _, row in
                            HStack(spacing: 6) {
                                ForEach(row) { btn in
                                    Button {
                                        if let data = btn.callbackData {
                                            onBotCallback(data)
                                        } else if let urlStr = btn.urlString, let url = URL(string: urlStr) {
                                            openURL(url)
                                        }
                                    } label: {
                                        Text(btn.text)
                                            .font(.caption.bold())
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 6)
                                            .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }

                if !isBorderlessPhoto {
                    HStack(spacing: 6) {
                        if message.contentTypeLabel != "Text" {
                            Text(message.contentTypeLabel)
                                .font(.caption2)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.15), in: Capsule())
                        }
                        if message.isEdited {
                            Text("已编辑")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Text(message.date, style: .time)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if message.isOutgoing && !isChannel {
                            readReceiptIcon(isOverlay: false)
                        }
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if isBorderlessPhoto {
                    HStack(spacing: 4) {
                        if message.isEdited {
                            Text("已编辑")
                        }
                        Text(message.date, style: .time)
                        if message.isOutgoing && !isChannel {
                            readReceiptIcon(isOverlay: true)
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.45), in: Capsule())
                    .padding(8)
                }
            }
            .padding(isBorderlessPhoto ? 0 : 10)
            .background {
                if !isBorderlessPhoto {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(
                            (message.isOutgoing && !isChannel)
                            ? TelegramTheme.outgoingBubble
                            : TelegramTheme.incomingBubble
                        )
                }
            }
            .shadow(color: .black.opacity(isBorderlessPhoto ? 0.12 : 0.06), radius: isBorderlessPhoto ? 4 : 2, y: 1)
            .contextMenu {
                Button(action: onReply) {
                    Label("回复", systemImage: "arrowshape.turn.up.left")
                }
                Button(action: onForward) {
                    Label("转发", systemImage: "arrowshape.turn.up.right")
                }
                if message.isOutgoing && message.media == nil {
                    Button(action: onEdit) {
                        Label("编辑", systemImage: "pencil")
                    }
                }
                Button {
                    #if os(iOS)
                    UIPasteboard.general.string = message.displayBody
                    #elseif os(macOS)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(message.displayBody, forType: .string)
                    #endif
                } label: {
                    Label("复制", systemImage: "doc.on.doc")
                }
                if !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button(action: onTranslate) {
                        Label(
                            (hasCachedTranslation && translatedText != nil) ? "隐藏译文" : "翻译",
                            systemImage: "translate"
                        )
                    }
                    if let translatedText {
                        Button {
                            #if os(iOS)
                            UIPasteboard.general.string = translatedText
                            #elseif os(macOS)
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(translatedText, forType: .string)
                            #endif
                        } label: {
                            Label("复制译文", systemImage: "doc.on.doc.fill")
                        }
                    }
                    Menu("翻译语言：\(targetLanguageLabel)") {
                        ForEach(TranslationTargetLanguage.allCases) { lang in
                            Button {
                                onSelectLanguage(lang)
                            } label: {
                                HStack {
                                    Text(lang.rawValue)
                                    if lang.rawValue == targetLanguageLabel {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                }
                Menu("表情回应") {
                    ForEach(["👍", "❤️", "😂", "🔥", "👏"], id: \.self) { emoji in
                        Button(emoji) { onReaction(emoji) }
                    }
                }
                if showSenderAvatar && message.isOutgoing {
                    Button(action: onShowViewers) {
                        Label("查看已读成员", systemImage: "eye")
                    }
                }
                Divider()
                Button(role: .destructive, action: onDelete) {
                    Label("删除 / 撤回", systemImage: "trash")
                }
            }

            if !message.isOutgoing && !isChannel { Spacer(minLength: 48) }
        }
    }

    @ViewBuilder
    private func readReceiptIcon(isOverlay: Bool) -> some View {
        let unreadColor: Color = isOverlay ? .white.opacity(0.85) : .secondary
        let readColor: Color = isOverlay ? .white : TelegramTheme.brandBlue

        if message.isPending {
            Image(systemName: "clock")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(unreadColor)
        } else if isRead {
            HStack(spacing: -5) {
                Image(systemName: "checkmark")
                Image(systemName: "checkmark")
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(readColor)
        } else {
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(unreadColor)
        }
    }
}

private struct MessageViewersSheet: View {
    @EnvironmentObject var telegram: TelegramService
    @Environment(\.dismiss) private var dismiss

    let chatId: Int64
    let message: MessageItem

    @State private var viewers: [MessageViewerItem] = []
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("正在加载已读成员...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if viewers.isEmpty {
                    ContentUnavailableView(
                        "暂无已读记录",
                        systemImage: "eye.slash",
                        description: Text("目前尚无其他成员阅读此消息，或该群组人数/消息时间超出 Telegram 已读统计范围。")
                    )
                } else {
                    List {
                        Section("已读成员 (\(viewers.count))") {
                            ForEach(viewers) { viewer in
                                HStack(spacing: 10) {
                                    AvatarView(
                                        fileId: viewer.avatarFileId,
                                        title: viewer.name,
                                        peerId: viewer.id,
                                        size: 36
                                    )
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(viewer.name)
                                            .font(.subheadline.weight(.medium))
                                        Text(viewer.viewDate, style: .relative)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(viewer.viewDate, style: .time)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("已读详情")
            .platformInlineNavTitle()
            .toolbar {
                ToolbarItem(placement: .platformTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                viewers = await telegram.fetchMessageViewers(chatId: chatId, messageId: message.id)
                isLoading = false
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 420)
        #endif
    }
}
