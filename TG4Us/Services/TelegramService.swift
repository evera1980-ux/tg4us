import Foundation
import TDLibKit

@MainActor
final class TelegramService: ObservableObject {
    @Published var authStep: AuthStep = .connecting
    @Published var chats: [ChatSummary] = []
    @Published var chatFolders: [ChatFolderItem] = []
    @Published var forumTopicsByChat: [Int64: [ForumTopicItem]] = [:]
    @Published var messagesByChat: [Int64: [MessageItem]] = [:]
    @Published var allRecentMessages: [MessageItem] = []
    @Published var pendingJumpTarget: MessageJumpTarget?
    @Published var filesById: [Int: TDLibKit.File] = [:]
    @Published var isLoadingChats = false
    @Published var loadingHistoryChatIds: Set<Int64> = []
    @Published var exhaustedHistoryChatIds: Set<Int64> = []
    @Published var lastViewedMessageIdByChat: [Int64: Int64] = [:]
    @Published var statusBanner: String?

    private var initialHistoryLoadedChatIds: Set<Int64> = []

    var onNewMessageReceived: ((Int64, String, [MessageItem]) -> Void)?

    private var manager: TDLibClientManager?
    private var client: TDLibClient?
    private var credentials: APICredentials?

    private var chatMap: [Int64: ChatSummary] = [:]
    private var usersById: [Int64: String] = [:]
    private var userAvatarsById: [Int64: Int] = [:]
    private var forumSupergroupIds: Set<Int64> = []
    private var rawChatsById: [Int64: Chat] = [:]
    private var requestedFileIds: Set<Int> = []

    init() {
        if let saved = CredentialsStore.load() {
            start(with: saved)
        } else {
            authStep = .needsCredentials
        }
    }

    func saveCredentialsAndStart(_ creds: APICredentials) {
        CredentialsStore.save(creds)
        start(with: creds)
    }

    func start(with creds: APICredentials) {
        self.credentials = creds
        self.authStep = .connecting
        self.statusBanner = nil

        let manager = TDLibClientManager()
        self.manager = manager

        self.client = manager.createClient { [weak self] data, tdClient in
            do {
                let update = try tdClient.decoder.decode(Update.self, from: data)
                Task { @MainActor [weak self] in
                    self?.handleUpdate(update)
                }
            } catch {
                // Ignore unknown or non-critical update decoding errors
            }
        }
    }

    func submitPhoneNumber(_ phone: String) {
        guard let client else { return }
        statusBanner = nil
        Task {
            do {
                _ = try await client.setAuthenticationPhoneNumber(
                    phoneNumber: phone.trimmingCharacters(in: .whitespacesAndNewlines),
                    settings: nil
                )
            } catch {
                statusBanner = "Phone error: \(error.localizedDescription)"
            }
        }
    }

    func submitAuthCode(_ code: String) {
        guard let client else { return }
        statusBanner = nil
        Task {
            do {
                _ = try await client.checkAuthenticationCode(
                    code: code.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            } catch {
                statusBanner = "Code error: \(error.localizedDescription)"
            }
        }
    }

    func submitPassword(_ password: String) {
        guard let client else { return }
        statusBanner = nil
        Task {
            do {
                _ = try await client.checkAuthenticationPassword(password: password)
            } catch {
                statusBanner = "Password error: \(error.localizedDescription)"
            }
        }
    }

    /// Automatically loads all chats in the main chat list until TDLib signals completion (404).
    func loadAllChats() {
        guard let client, !isLoadingChats else { return }
        isLoadingChats = true
        Task {
            defer { isLoadingChats = false }
            while true {
                do {
                    _ = try await client.loadChats(chatList: .chatListMain, limit: 100)
                } catch {
                    // TDLib throws 404 when all chats in the list have been loaded
                    break
                }
            }
        }
    }

    func saveLastViewedMessageId(_ messageId: Int64, for chatId: Int64) {
        lastViewedMessageIdByChat[chatId] = messageId
        UserDefaults.standard.set(messageId, forKey: "tg4us.lastViewed.\(chatId)")
    }

    func restoreLastViewedMessageId(for chatId: Int64) -> Int64? {
        if let cached = lastViewedMessageIdByChat[chatId] {
            return cached
        }
        let saved = UserDefaults.standard.object(forKey: "tg4us.lastViewed.\(chatId)") as? Int64
        if let saved {
            lastViewedMessageIdByChat[chatId] = saved
        }
        return saved
    }

    /// Loads initial history once per chat: instant local tdlib-db first, then 1 lightweight page from server.
    func ensureInitialHistoryLoaded(for chatId: Int64) {
        if initialHistoryLoadedChatIds.contains(chatId), !(messagesByChat[chatId]?.isEmpty ?? true) {
            return
        }
        guard let client,
              !loadingHistoryChatIds.contains(chatId),
              !exhaustedHistoryChatIds.contains(chatId) else { return }

        initialHistoryLoadedChatIds.insert(chatId)
        loadingHistoryChatIds.insert(chatId)

        let savedAnchorId = restoreLastViewedMessageId(for: chatId)

        Task {
            defer { loadingHistoryChatIds.remove(chatId) }

            // 1. Instant local read from tdlib-db (zero network)
            if let anchorId = savedAnchorId {
                if let localAnchor = try? await client.getChatHistory(
                    chatId: chatId,
                    fromMessageId: anchorId,
                    limit: 40,
                    offset: -15,
                    onlyLocal: true
                ) {
                    let items = (localAnchor.messages ?? []).map { makeMessageItem(from: $0) }
                    if !items.isEmpty {
                        mergeMessages(items, into: chatId)
                    }
                }
            }

            if let localLatest = try? await client.getChatHistory(
                chatId: chatId,
                fromMessageId: 0,
                limit: 40,
                offset: 0,
                onlyLocal: true
            ) {
                let items = (localLatest.messages ?? []).map { makeMessageItem(from: $0) }
                if !items.isEmpty {
                    mergeMessages(items, into: chatId)
                }
            }

            // 2. Single lightweight page from server to catch messages received while offline
            do {
                let remoteLatest = try await client.getChatHistory(
                    chatId: chatId,
                    fromMessageId: 0,
                    limit: 35,
                    offset: 0,
                    onlyLocal: false
                )
                let remoteItems = (remoteLatest.messages ?? []).map { makeMessageItem(from: $0) }
                if !remoteItems.isEmpty {
                    mergeMessages(remoteItems, into: chatId)
                }

                // If user's saved reading anchor isn't in local cache yet, fetch its small surrounding window once
                if let anchorId = savedAnchorId,
                   !(messagesByChat[chatId]?.contains(where: { $0.id == anchorId }) ?? false) {
                    if let remoteAnchor = try? await client.getChatHistory(
                        chatId: chatId,
                        fromMessageId: anchorId,
                        limit: 35,
                        offset: -15,
                        onlyLocal: false
                    ) {
                        let anchorItems = (remoteAnchor.messages ?? []).map { makeMessageItem(from: $0) }
                        if !anchorItems.isEmpty {
                            mergeMessages(anchorItems, into: chatId)
                        }
                    }
                }
            } catch {
                if (messagesByChat[chatId] ?? []).isEmpty {
                    statusBanner = "History error: \(error.localizedDescription)"
                }
            }
        }
    }

    /// Loads one older page when the user scrolls to the top of a chat.
    func loadOlderHistoryPage(for chatId: Int64) {
        guard let client,
              !loadingHistoryChatIds.contains(chatId),
              !exhaustedHistoryChatIds.contains(chatId) else { return }

        loadingHistoryChatIds.insert(chatId)
        Task {
            defer { loadingHistoryChatIds.remove(chatId) }
            let fromMessageId = messagesByChat[chatId]?.first?.id ?? 0
            do {
                let result = try await client.getChatHistory(
                    chatId: chatId,
                    fromMessageId: fromMessageId,
                    limit: 50,
                    offset: 0,
                    onlyLocal: false
                )
                let rawMessages = result.messages ?? []
                if rawMessages.isEmpty {
                    exhaustedHistoryChatIds.insert(chatId)
                    return
                }
                let items = rawMessages.map { makeMessageItem(from: $0) }
                let previousCount = messagesByChat[chatId]?.count ?? 0
                mergeMessages(items, into: chatId)
                if (messagesByChat[chatId]?.count ?? 0) == previousCount {
                    exhaustedHistoryChatIds.insert(chatId)
                }
            } catch {
                // Ignore transient history pagination error
            }
        }
    }

    func requestFileDownload(fileId: Int, priority: Int = 16) {
        if let existing = filesById[fileId], existing.local.isDownloadingCompleted, !existing.local.path.isEmpty {
            return
        }
        guard !requestedFileIds.contains(fileId), let client else { return }
        requestedFileIds.insert(fileId)

        Task {
            do {
                let file = try await client.downloadFile(
                    fileId: fileId,
                    limit: 0,
                    offset: 0,
                    priority: priority,
                    synchronous: false
                )
                filesById[file.id] = file
            } catch {
                requestedFileIds.remove(fileId)
            }
        }
    }

    func localFileURL(for fileId: Int) -> URL? {
        guard let file = filesById[fileId],
              file.local.isDownloadingCompleted,
              !file.local.path.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: file.local.path)
    }

    func downloadProgress(for fileId: Int) -> Double? {
        guard let file = filesById[fileId] else { return nil }
        if file.local.isDownloadingCompleted { return 1.0 }
        guard file.local.isDownloadingActive, file.size > 0 else { return nil }
        return Double(file.local.downloadedSize) / Double(file.size)
    }

    func markMessagesAsRead(chatId: Int64, messageIds: [Int64]) {
        guard let client, !messageIds.isEmpty else { return }
        let tailIds = Array(messageIds.suffix(30))
        Task {
            _ = try? await client.viewMessages(
                chatId: chatId,
                forceRead: true,
                messageIds: tailIds,
                source: nil
            )
        }
    }

    func sendTextMessage(_ text: String, to chatId: Int64, replyToMessageId: Int64? = nil, forumTopicId: Int? = nil) {
        guard let client else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let replyTo: InputMessageReplyTo? = replyToMessageId.map {
            .inputMessageReplyToMessage(InputMessageReplyToMessage(checklistTaskId: 0, messageId: $0, pollOptionId: "", quote: nil))
        }
        let topic: MessageTopic? = forumTopicId.map {
            .messageTopicForum(MessageTopicForum(forumTopicId: $0))
        }

        Task {
            do {
                let input = InputMessageContent.inputMessageText(
                    InputMessageText(
                        clearDraft: true,
                        linkPreviewOptions: nil,
                        text: FormattedText(entities: [], text: trimmed)
                    )
                )
                _ = try await client.sendMessage(
                    chatId: chatId,
                    inputMessageContent: input,
                    options: nil,
                    replyMarkup: nil,
                    replyTo: replyTo,
                    topicId: topic
                )
            } catch {
                statusBanner = "Send error: \(error.localizedDescription)"
            }
        }
    }

    func sendPhoto(fileURL: URL, caption: String = "", to chatId: Int64, replyToMessageId: Int64? = nil) {
        guard let client else { return }
        let replyTo: InputMessageReplyTo? = replyToMessageId.map {
            .inputMessageReplyToMessage(InputMessageReplyToMessage(checklistTaskId: 0, messageId: $0, pollOptionId: "", quote: nil))
        }
        Task {
            do {
                let input = InputMessageContent.inputMessagePhoto(
                    InputMessagePhoto(
                        caption: caption.isEmpty ? nil : FormattedText(entities: [], text: caption),
                        hasSpoiler: false,
                        photo: InputPhoto(
                            addedStickerFileIds: [],
                            height: 0,
                            photo: .inputFileLocal(InputFileLocal(path: fileURL.path)),
                            thumbnail: nil,
                            video: nil,
                            width: 0
                        ),
                        selfDestructType: nil,
                        showCaptionAboveMedia: false
                    )
                )
                _ = try await client.sendMessage(
                    chatId: chatId,
                    inputMessageContent: input,
                    options: nil,
                    replyMarkup: nil,
                    replyTo: replyTo,
                    topicId: nil
                )
            } catch {
                statusBanner = "Send photo error: \(error.localizedDescription)"
            }
        }
    }

    func sendDocument(fileURL: URL, caption: String = "", to chatId: Int64, replyToMessageId: Int64? = nil) {
        guard let client else { return }
        let replyTo: InputMessageReplyTo? = replyToMessageId.map {
            .inputMessageReplyToMessage(InputMessageReplyToMessage(checklistTaskId: 0, messageId: $0, pollOptionId: "", quote: nil))
        }
        Task {
            do {
                let input = InputMessageContent.inputMessageDocument(
                    InputMessageDocument(
                        caption: caption.isEmpty ? nil : FormattedText(entities: [], text: caption),
                        document: InputDocument(
                            disableContentTypeDetection: false,
                            document: .inputFileLocal(InputFileLocal(path: fileURL.path)),
                            thumbnail: nil
                        )
                    )
                )
                _ = try await client.sendMessage(
                    chatId: chatId,
                    inputMessageContent: input,
                    options: nil,
                    replyMarkup: nil,
                    replyTo: replyTo,
                    topicId: nil
                )
            } catch {
                statusBanner = "Send file error: \(error.localizedDescription)"
            }
        }
    }

    func editMessage(chatId: Int64, messageId: Int64, newText: String) {
        guard let client else { return }
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        Task {
            do {
                let input = InputMessageContent.inputMessageText(
                    InputMessageText(
                        clearDraft: false,
                        linkPreviewOptions: nil,
                        text: FormattedText(entities: [], text: trimmed)
                    )
                )
                _ = try await client.editMessageText(
                    chatId: chatId,
                    inputMessageContent: input,
                    messageId: messageId,
                    replyMarkup: nil
                )
            } catch {
                statusBanner = "Edit error: \(error.localizedDescription)"
            }
        }
    }

    func deleteMessage(chatId: Int64, messageId: Int64, revoke: Bool = true) {
        guard let client else { return }
        Task {
            do {
                _ = try await client.deleteMessages(chatId: chatId, messageIds: [messageId], revoke: revoke)
                if var list = messagesByChat[chatId] {
                    list.removeAll { $0.id == messageId }
                    messagesByChat[chatId] = list
                }
            } catch {
                statusBanner = "Delete error: \(error.localizedDescription)"
            }
        }
    }

    func forwardMessages(fromChatId: Int64, messageIds: [Int64], toChatId: Int64) {
        guard let client, !messageIds.isEmpty else { return }
        Task {
            do {
                _ = try await client.forwardMessages(
                    chatId: toChatId,
                    fromChatId: fromChatId,
                    messageIds: messageIds,
                    options: nil,
                    removeCaption: false,
                    sendCopy: false,
                    topicId: nil
                )
            } catch {
                statusBanner = "Forward error: \(error.localizedDescription)"
            }
        }
    }

    func addReaction(emoji: String, to messageId: Int64, in chatId: Int64) {
        guard let client else { return }
        Task {
            _ = try? await client.addMessageReaction(
                chatId: chatId,
                isBig: false,
                messageId: messageId,
                reactionType: .reactionTypeEmoji(ReactionTypeEmoji(emoji: emoji)),
                updateRecentReactions: true
            )
        }
    }

    func loadFolderChats(folderId: Int) {
        guard let client else { return }
        Task {
            _ = try? await client.loadChats(chatList: .chatListFolder(ChatListFolder(chatFolderId: folderId)), limit: 100)
        }
    }

    func fetchForumTopics(for chatId: Int64) {
        guard let client else { return }
        Task {
            do {
                let result = try await client.getForumTopics(
                    chatId: chatId,
                    excludeClosed: false,
                    excludeOpen: false,
                    iconCustomEmojiId: nil,
                    limit: 50,
                    offsetDate: 0,
                    offsetForumTopicId: 0,
                    offsetMessageId: 0,
                    query: ""
                )
                let items = result.topics.map { topic in
                    ForumTopicItem(
                        id: topic.info.forumTopicId,
                        name: topic.info.name,
                        unreadCount: topic.unreadCount,
                        isClosed: topic.info.isClosed
                    )
                }
                forumTopicsByChat[chatId] = items
            } catch {
                // Not a forum or unavailable
            }
        }
    }

    func triggerBotCallback(chatId: Int64, messageId: Int64, data: Data) {
        guard let client else { return }
        Task {
            do {
                let answer = try await client.getCallbackQueryAnswer(
                    chatId: chatId,
                    messageId: messageId,
                    payload: .callbackQueryPayloadData(CallbackQueryPayloadData(data: data))
                )
                if !answer.text.isEmpty {
                    statusBanner = answer.text
                }
            } catch {
                statusBanner = "Bot action error: \(error.localizedDescription)"
            }
        }
    }

    func togglePinChat(chatId: Int64) {
        guard let client, let chat = chatMap[chatId] else { return }
        let newState = !chat.isPinned
        Task {
            _ = try? await client.toggleChatIsPinned(chatId: chatId, chatList: .chatListMain, isPinned: newState)
        }
    }

    func toggleMuteChat(chatId: Int64) {
        guard let client, let rawChat = rawChatsById[chatId] else { return }
        let currentlyMuted = (chatMap[chatId]?.isMuted ?? false)
        let newMuteFor = currentlyMuted ? 0 : 2_147_483_647
        let orig = rawChat.notificationSettings
        let settings = ChatNotificationSettings(
            disableMentionNotifications: orig.disableMentionNotifications,
            disablePinnedMessageNotifications: orig.disablePinnedMessageNotifications,
            muteFor: newMuteFor,
            muteStories: orig.muteStories,
            showPreview: orig.showPreview,
            showStoryPoster: orig.showStoryPoster,
            soundId: orig.soundId,
            storySoundId: orig.storySoundId,
            useDefaultDisableMentionNotifications: orig.useDefaultDisableMentionNotifications,
            useDefaultDisablePinnedMessageNotifications: orig.useDefaultDisablePinnedMessageNotifications,
            useDefaultMuteFor: false,
            useDefaultMuteStories: orig.useDefaultMuteStories,
            useDefaultShowPreview: orig.useDefaultShowPreview,
            useDefaultShowStoryPoster: orig.useDefaultShowStoryPoster,
            useDefaultSound: orig.useDefaultSound,
            useDefaultStorySound: orig.useDefaultStorySound
        )
        Task {
            _ = try? await client.setChatNotificationSettings(chatId: chatId, notificationSettings: settings)
        }
    }

    func saveDraft(_ text: String, for chatId: Int64) {
        guard let client else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft: DraftMessage? = trimmed.isEmpty ? nil : DraftMessage(
            content: .draftMessageContentText(
                DraftMessageContentText(
                    linkPreviewOptions: nil,
                    text: FormattedText(entities: [], text: text)
                )
            ),
            date: Int(Foundation.Date().timeIntervalSince1970),
            effectId: 0,
            replyTo: nil,
            suggestedPostInfo: nil
        )
        Task {
            _ = try? await client.setChatDraftMessage(chatId: chatId, draftMessage: draft, topicId: nil)
        }
    }

    func searchGlobalMessages(query: String, limit: Int = 30) async -> [MessageItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let client, !trimmed.isEmpty else { return [] }
        do {
            let result = try await client.searchMessages(
                chatList: .chatListMain,
                chatTypeFilter: nil,
                filter: nil,
                limit: limit,
                maxDate: 0,
                minDate: 0,
                offset: "",
                query: trimmed
            )
            return result.messages.map { makeMessageItem(from: $0) }
        } catch {
            return []
        }
    }

    func searchChatMessages(chatId: Int64, query: String, limit: Int = 8) async -> [MessageItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let client, !trimmed.isEmpty else { return [] }
        do {
            let result = try await client.searchChatMessages(
                chatId: chatId,
                filter: nil,
                fromMessageId: 0,
                limit: limit,
                offset: 0,
                query: trimmed,
                senderId: nil,
                topicId: nil
            )
            return result.messages.map { makeMessageItem(from: $0) }
        } catch {
            return []
        }
    }

    func jumpToMessage(chatId: Int64, messageId: Int64) {
        Task {
            let alreadyLoaded = messagesByChat[chatId]?.contains(where: { $0.id == messageId }) ?? false
            if !alreadyLoaded, let client {
                if let result = try? await client.getChatHistory(
                    chatId: chatId,
                    fromMessageId: messageId,
                    limit: 35,
                    offset: -15,
                    onlyLocal: false
                ) {
                    let items = (result.messages ?? []).map { makeMessageItem(from: $0) }
                    if !items.isEmpty {
                        mergeMessages(items, into: chatId)
                    }
                }
            }
            pendingJumpTarget = MessageJumpTarget(chatId: chatId, messageId: messageId)
        }
    }

    func logout() {
        guard let client else { return }
        Task {
            _ = try? await client.logOut()
        }
    }

    // MARK: - Update Handling

    private func handleUpdate(_ update: Update) {
        switch update {
        case .updateAuthorizationState(let stateUpdate):
            handleAuthorizationState(stateUpdate.authorizationState)

        case .updateFile(let fileUpdate):
            filesById[fileUpdate.file.id] = fileUpdate.file

        case .updateUser(let userUpdate):
            let user = userUpdate.user
            let fullName = [user.firstName, user.lastName]
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            usersById[user.id] = fullName.isEmpty ? "User \(user.id)" : fullName
            if let smallPhotoId = user.profilePhoto?.small.id {
                userAvatarsById[user.id] = smallPhotoId
                requestFileDownload(fileId: smallPhotoId, priority: 4)
            }

        case .updateMessageContent(let contentUpdate):
            if var list = messagesByChat[contentUpdate.chatId],
               let idx = list.firstIndex(where: { $0.id == contentUpdate.messageId }) {
                let extracted = TDLibContentFormatter.extract(from: contentUpdate.newContent)
                list[idx].text = extracted.text
                list[idx].contentTypeLabel = extracted.typeLabel
                list[idx].media = extracted.media
                list[idx].isEdited = true
                messagesByChat[contentUpdate.chatId] = list
            }

        case .updateDeleteMessages(let deleteUpdate):
            if deleteUpdate.isPermanent, var list = messagesByChat[deleteUpdate.chatId] {
                let deletedIds = Set(deleteUpdate.messageIds)
                list.removeAll { deletedIds.contains($0.id) }
                messagesByChat[deleteUpdate.chatId] = list
            }

        case .updateMessageInteractionInfo(let infoUpdate):
            if var list = messagesByChat[infoUpdate.chatId],
               let idx = list.firstIndex(where: { $0.id == infoUpdate.messageId }) {
                list[idx].reactions = extractReactions(from: infoUpdate.interactionInfo)
                messagesByChat[infoUpdate.chatId] = list
            }

        case .updateMessageSendSucceeded(let sendUpdate):
            let item = makeMessageItem(from: sendUpdate.message)
            if var list = messagesByChat[item.chatId] {
                list.removeAll { $0.id == sendUpdate.oldMessageId }
                messagesByChat[item.chatId] = list
            }
            allRecentMessages.removeAll { $0.id == sendUpdate.oldMessageId }
            mergeMessages([item], into: item.chatId)
            allRecentMessages.insert(item, at: 0)
            if allRecentMessages.count > 500 {
                allRecentMessages.removeLast(allRecentMessages.count - 500)
            }

        case .updateMessageSendFailed(let failUpdate):
            let item = makeMessageItem(from: failUpdate.message)
            if var list = messagesByChat[item.chatId] {
                list.removeAll { $0.id == failUpdate.oldMessageId }
                messagesByChat[item.chatId] = list
            }
            mergeMessages([item], into: item.chatId)
            statusBanner = "发送失败：\(failUpdate.error.message)"

        case .updateNewChat(let newChat):
            rawChatsById[newChat.chat.id] = newChat.chat
            upsertChat(from: newChat.chat)

        case .updateChatTitle(let titleUpdate):
            if var summary = chatMap[titleUpdate.chatId] {
                summary.title = titleUpdate.title
                chatMap[titleUpdate.chatId] = summary
                refreshSortedChats()
            }

        case .updateChatLastMessage(let lastMsgUpdate):
            if var summary = chatMap[lastMsgUpdate.chatId] {
                if let msg = lastMsgUpdate.lastMessage {
                    let extracted = TDLibContentFormatter.extract(from: msg.content)
                    summary.lastMessagePreview = extracted.text.isEmpty ? "[\(extracted.typeLabel)]" : extracted.text
                    summary.lastMessageDate = Foundation.Date(timeIntervalSince1970: TimeInterval(msg.date))
                }
                for pos in lastMsgUpdate.positions {
                    if case .chatListMain = pos.list {
                        summary.order = pos.order.rawValue
                    }
                }
                chatMap[lastMsgUpdate.chatId] = summary
                refreshSortedChats()
            }

        case .updateChatFolders(let foldersUpdate):
            chatFolders = foldersUpdate.chatFolders.map {
                ChatFolderItem(id: $0.id, title: $0.name.text.text)
            }
            for folder in chatFolders {
                loadFolderChats(folderId: folder.id)
            }

        case .updateSupergroup(let sgUpdate):
            if sgUpdate.supergroup.isForum {
                forumSupergroupIds.insert(sgUpdate.supergroup.id)
            } else {
                forumSupergroupIds.remove(sgUpdate.supergroup.id)
            }

        case .updateChatDraftMessage(let draftUpdate):
            if var summary = chatMap[draftUpdate.chatId] {
                if let draft = draftUpdate.draftMessage,
                   case .draftMessageContentText(let txt) = draft.content {
                    summary.draftText = txt.text.text
                } else {
                    summary.draftText = ""
                }
                chatMap[draftUpdate.chatId] = summary
                refreshSortedChats()
            }

        case .updateChatNotificationSettings(let notifUpdate):
            if var summary = chatMap[notifUpdate.chatId] {
                summary.isMuted = notifUpdate.notificationSettings.muteFor > 0
                chatMap[notifUpdate.chatId] = summary
                refreshSortedChats()
            }

        case .updateChatPosition(let posUpdate):
            if var summary = chatMap[posUpdate.chatId] {
                switch posUpdate.position.list {
                case .chatListMain:
                    summary.order = posUpdate.position.order.rawValue
                    summary.isPinned = posUpdate.position.isPinned
                case .chatListFolder(let folder):
                    if posUpdate.position.order.rawValue > 0 {
                        summary.folderIds.insert(folder.chatFolderId)
                    } else {
                        summary.folderIds.remove(folder.chatFolderId)
                    }
                default:
                    break
                }
                chatMap[posUpdate.chatId] = summary
                refreshSortedChats()
            }

        case .updateChatPermissions(let permUpdate):
            if var summary = chatMap[permUpdate.chatId] {
                summary.canSendMessages = permUpdate.permissions.canSendBasicMessages
                chatMap[permUpdate.chatId] = summary
                refreshSortedChats()
            }

        case .updateChatReadInbox(let readUpdate):
            if var summary = chatMap[readUpdate.chatId] {
                summary.unreadCount = readUpdate.unreadCount
                summary.lastReadInboxMessageId = readUpdate.lastReadInboxMessageId
                chatMap[readUpdate.chatId] = summary
                refreshSortedChats()
            }

        case .updateChatReadOutbox(let readOutboxUpdate):
            if var summary = chatMap[readOutboxUpdate.chatId] {
                summary.lastReadOutboxMessageId = readOutboxUpdate.lastReadOutboxMessageId
                chatMap[readOutboxUpdate.chatId] = summary
                refreshSortedChats()
            }

        case .updateNewMessage(let newMsg):
            let item = makeMessageItem(from: newMsg.message)
            mergeMessages([item], into: item.chatId)

            if let media = item.media, media.kind == .photo {
                requestFileDownload(fileId: media.fileId, priority: 12)
            }

            allRecentMessages.insert(item, at: 0)
            if allRecentMessages.count > 500 {
                allRecentMessages.removeLast(allRecentMessages.count - 500)
            }

            if authStep == .ready {
                let updatedMessages = messagesByChat[item.chatId] ?? [item]
                onNewMessageReceived?(item.chatId, item.chatTitle, updatedMessages)
            }

        default:
            break
        }
    }

    private func handleAuthorizationState(_ state: AuthorizationState) {
        switch state {
        case .authorizationStateWaitTdlibParameters:
            authStep = .connecting
            setTdlibParameters()

        case .authorizationStateWaitPhoneNumber:
            authStep = .waitPhoneNumber

        case .authorizationStateWaitCode(let info):
            let codeTypeDesc = "\(info.codeInfo.type)"
            authStep = .waitCode(codeInfo: codeTypeDesc)

        case .authorizationStateWaitPassword(let info):
            authStep = .waitPassword(hint: info.passwordHint.isEmpty ? nil : info.passwordHint)

        case .authorizationStateReady:
            authStep = .ready
            loadAllChats()

        case .authorizationStateLoggingOut, .authorizationStateClosing:
            authStep = .connecting

        case .authorizationStateClosed:
            authStep = .loggedOut
            chats = []
            chatMap = [:]
            messagesByChat = [:]
            allRecentMessages = []
            filesById = [:]
            requestedFileIds = []
            exhaustedHistoryChatIds = []

        default:
            break
        }
    }

    private func setTdlibParameters() {
        guard let client, let creds = credentials else {
            authStep = .needsCredentials
            return
        }

        Task {
            do {
                let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].path
                let dbDir = "\(docs)/tdlib-db"
                let filesDir = "\(docs)/tdlib-files"

                #if os(macOS)
                let deviceModel = "Mac"
                #else
                let deviceModel = "iPhone"
                #endif

                _ = try await client.setTdlibParameters(
                    apiHash: creds.apiHash,
                    apiId: creds.apiId,
                    applicationVersion: "1.0.0",
                    databaseDirectory: dbDir,
                    databaseEncryptionKey: Data(),
                    deviceModel: deviceModel,
                    filesDirectory: filesDir,
                    systemLanguageCode: Locale.current.language.languageCode?.identifier ?? "en",
                    systemVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                    useChatInfoDatabase: true,
                    useFileDatabase: true,
                    useMessageDatabase: true,
                    useSecretChats: false,
                    useTestDc: false
                )
            } catch {
                authStep = .error("TDLib init failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Helpers

    private func upsertChat(from chat: Chat) {
        var mainOrder: Int64 = 0
        var isPinned = false
        var folderIds = Set<Int>()
        for pos in chat.positions {
            switch pos.list {
            case .chatListMain:
                mainOrder = pos.order.rawValue
                isPinned = pos.isPinned
            case .chatListFolder(let folder):
                if pos.order.rawValue > 0 {
                    folderIds.insert(folder.chatFolderId)
                }
            default:
                break
            }
        }

        var preview = ""
        var date: Foundation.Date?
        if let lastMsg = chat.lastMessage {
            let extracted = TDLibContentFormatter.extract(from: lastMsg.content)
            preview = extracted.text.isEmpty ? "[\(extracted.typeLabel)]" : extracted.text
            date = Foundation.Date(timeIntervalSince1970: TimeInterval(lastMsg.date))
        }

        let kind: ChatKind
        var isForum = false
        switch chat.type {
        case .chatTypeSupergroup(let sg):
            kind = sg.isChannel ? .channel : .group
            isForum = forumSupergroupIds.contains(sg.supergroupId)
        case .chatTypeBasicGroup:
            kind = .group
        case .chatTypePrivate, .chatTypeSecret:
            kind = .privateChat
        }

        var draftText = ""
        if let draft = chat.draftMessage,
           case .draftMessageContentText(let txt) = draft.content {
            draftText = txt.text.text
        }

        let avatarId = chat.photo?.small.id
        if let avatarId {
            requestFileDownload(fileId: avatarId, priority: 6)
        }

        let summary = ChatSummary(
            id: chat.id,
            title: chat.title,
            unreadCount: chat.unreadCount,
            lastMessagePreview: preview,
            lastMessageDate: date,
            order: mainOrder,
            kind: kind,
            canSendMessages: chat.permissions.canSendBasicMessages,
            avatarFileId: avatarId,
            lastReadInboxMessageId: chat.lastReadInboxMessageId,
            lastReadOutboxMessageId: chat.lastReadOutboxMessageId,
            isPinned: isPinned,
            isMuted: chat.notificationSettings.muteFor > 0,
            isForum: isForum,
            draftText: draftText,
            folderIds: folderIds
        )
        chatMap[chat.id] = summary
        refreshSortedChats()
    }

    private func refreshSortedChats() {
        chats = chatMap.values
            .filter { $0.order > 0 }
            .sorted { $0.order > $1.order }
    }

    private func makeMessageItem(from message: Message) -> MessageItem {
        let extracted = TDLibContentFormatter.extract(from: message.content)
        let chatTitle = chatMap[message.chatId]?.title ?? "Chat \(message.chatId)"
        let senderName = resolveSenderName(message.senderId, chatTitle: chatTitle)

        let senderUserId: Int64?
        let senderAvatarFileId: Int?
        if case .messageSenderUser(let userSender) = message.senderId {
            senderUserId = userSender.userId
            senderAvatarFileId = userAvatarsById[userSender.userId]
        } else {
            senderUserId = nil
            senderAvatarFileId = chatMap[message.chatId]?.avatarFileId
        }

        let replyToMessageId: Int64?
        if case .messageReplyToMessage(let reply) = message.replyTo {
            replyToMessageId = reply.messageId
        } else {
            replyToMessageId = nil
        }

        var forumTopicId: Int? = nil
        if case .messageTopicForum(let forum) = message.topicId {
            forumTopicId = forum.forumTopicId
        }

        return MessageItem(
            id: message.id,
            chatId: message.chatId,
            chatTitle: chatTitle,
            senderUserId: senderUserId,
            senderName: senderName,
            senderAvatarFileId: senderAvatarFileId,
            replyToMessageId: replyToMessageId,
            isOutgoing: message.isOutgoing,
            date: Foundation.Date(timeIntervalSince1970: TimeInterval(message.date)),
            text: extracted.text,
            contentTypeLabel: extracted.typeLabel,
            media: extracted.media,
            reactions: extractReactions(from: message.interactionInfo),
            isEdited: message.editDate > 0,
            isPending: message.sendingState != nil,
            forumTopicId: forumTopicId,
            inlineButtons: extractInlineButtons(from: message.replyMarkup)
        )
    }

    private func extractInlineButtons(from markup: ReplyMarkup?) -> [[InlineButtonItem]] {
        guard case .replyMarkupInlineKeyboard(let kb) = markup else { return [] }
        return kb.rows.enumerated().map { rIdx, row in
            row.enumerated().map { cIdx, btn in
                var cbData: Data?
                var urlStr: String?
                switch btn.type {
                case .inlineKeyboardButtonTypeCallback(let cb):
                    cbData = cb.data
                case .inlineKeyboardButtonTypeUrl(let u):
                    urlStr = u.url
                default:
                    break
                }
                return InlineButtonItem(
                    id: "\(rIdx)-\(cIdx)-\(btn.text)",
                    text: btn.text,
                    callbackData: cbData,
                    urlString: urlStr
                )
            }
        }
    }

    private func extractReactions(from info: MessageInteractionInfo?) -> [String] {
        guard let reactions = info?.reactions?.reactions else { return [] }
        return reactions.compactMap { item in
            if case .reactionTypeEmoji(let emoji) = item.type {
                return "\(emoji.emoji) \(item.totalCount)"
            }
            return nil
        }
    }

    private func resolveSenderName(_ sender: MessageSender, chatTitle: String) -> String {
        switch sender {
        case .messageSenderUser(let userSender):
            return usersById[userSender.userId] ?? "User \(userSender.userId)"
        case .messageSenderChat(let chatSender):
            return chatMap[chatSender.chatId]?.title ?? chatTitle
        }
    }

    private func mergeMessages(_ newItems: [MessageItem], into chatId: Int64) {
        var existing = messagesByChat[chatId] ?? []
        var byId = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })
        for item in newItems {
            byId[item.id] = item
        }
        existing = byId.values.sorted { $0.id < $1.id }
        messagesByChat[chatId] = existing
    }

    func fetchMessageViewers(chatId: Int64, messageId: Int64) async -> [MessageViewerItem] {
        guard let client else { return [] }
        do {
            let result = try await client.getMessageViewers(chatId: chatId, messageId: messageId)
            var items: [MessageViewerItem] = []
            for viewer in result.viewers {
                if usersById[viewer.userId] == nil {
                    if let user = try? await client.getUser(userId: viewer.userId) {
                        let fullName = [user.firstName, user.lastName]
                            .filter { !$0.isEmpty }
                            .joined(separator: " ")
                        usersById[user.id] = fullName.isEmpty ? "User \(user.id)" : fullName
                        if let smallPhotoId = user.profilePhoto?.small.id {
                            userAvatarsById[user.id] = smallPhotoId
                            requestFileDownload(fileId: smallPhotoId, priority: 4)
                        }
                    }
                }
                items.append(MessageViewerItem(
                    id: viewer.userId,
                    name: usersById[viewer.userId] ?? "User \(viewer.userId)",
                    avatarFileId: userAvatarsById[viewer.userId],
                    viewDate: Foundation.Date(timeIntervalSince1970: TimeInterval(viewer.viewDate))
                ))
            }
            return items
        } catch {
            return []
        }
    }
}
