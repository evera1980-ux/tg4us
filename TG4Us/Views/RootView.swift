import SwiftUI

enum TelegramUtilityDestination: String, Identifiable {
    case memory = "AI Memory"
    case liveStream = "Live Stream"
    case aiSettings = "AI Settings"

    var id: String { rawValue }
}

struct RootView: View {
    @EnvironmentObject var telegram: TelegramService

    var body: some View {
        Group {
            switch telegram.authStep {
            case .needsCredentials:
                CredentialsSetupView()

            case .connecting:
                VStack(spacing: 16) {
                    ProgressView()
                        .scaleEffect(1.2)
                    Text("Connecting to Telegram...")
                        .foregroundStyle(.secondary)
                }

            case .waitPhoneNumber, .waitCode, .waitPassword:
                AuthView()

            case .ready:
                MainSplitView()

            case .loggedOut:
                VStack(spacing: 16) {
                    Text("Logged Out")
                        .font(.title2.bold())
                    Button("Sign In Again") {
                        if let creds = CredentialsStore.load() {
                            telegram.start(with: creds)
                        } else {
                            telegram.authStep = .needsCredentials
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }

            case .error(let message):
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.orange)
                    Text(message)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                    Button("Reset API Credentials") {
                        CredentialsStore.clear()
                        telegram.authStep = .needsCredentials
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }
}

struct MainSplitView: View {
    @EnvironmentObject var telegram: TelegramService
    @EnvironmentObject var aiService: ChatAnalysisService
    @EnvironmentObject var memoryService: MemoryService

    @State private var selectedChatId: Int64?
    @State private var utilitySheet: TelegramUtilityDestination?

    private var selectedChat: ChatSummary? {
        guard let selectedChatId else { return nil }
        return telegram.chats.first(where: { $0.id == selectedChatId })
    }

    var body: some View {
        NavigationSplitView {
            ChatListView(
                selectedChatId: $selectedChatId,
                onOpenUtility: { dest in
                    utilitySheet = dest
                }
            )
            .navigationSplitViewColumnWidth(min: 270, ideal: 310, max: 380)
        } detail: {
            if let chat = selectedChat {
                ChatDetailView(chat: chat)
                    .id(chat.id)
            } else {
                ZStack {
                    TelegramTheme.chatWallpaper
                        .ignoresSafeArea()
                    Text("选择一个会话开始聊天")
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.28), in: Capsule())
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .sheet(item: $utilitySheet) { dest in
            NavigationStack {
                Group {
                    switch dest {
                    case .memory:
                        MemoryDashboardView()
                    case .liveStream:
                        AllMessagesStreamView()
                    case .aiSettings:
                        AISettingsView()
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .platformLeading) {
                        Button("关闭") { utilitySheet = nil }
                    }
                }
            }
            #if os(macOS)
            .frame(minWidth: 720, minHeight: 560)
            #endif
        }
        .onAppear {
            telegram.onNewMessageReceived = { chatId, chatTitle, messages in
                memoryService.scheduleAutoSyncIfEnabled(
                    chatId: chatId,
                    chatTitle: chatTitle,
                    messages: messages,
                    config: aiService.config,
                    fileURLResolver: { telegram.localFileURL(for: $0) }
                )
            }
        }
        .onChange(of: telegram.pendingJumpTarget) { _, target in
            guard let target else { return }
            utilitySheet = nil
            selectedChatId = target.chatId
        }
    }
}
