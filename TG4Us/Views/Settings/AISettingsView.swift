import SwiftUI

struct AISettingsView: View {
    @EnvironmentObject var aiService: ChatAnalysisService
    @EnvironmentObject var memoryService: MemoryService

    @State private var providerKind: AIProviderKind = .nvidiaNIM
    @State private var baseURL = ""
    @State private var apiKey = ""
    @State private var model = ""
    @State private var embeddingModel = ""
    @State private var useAutoRouting = true
    @State private var testStatus: String?
    @State private var isTesting = false
    @State private var savedNotice = false
    @State private var showingLogs = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Provider") {
                    Picker("服务商", selection: $providerKind) {
                        ForEach(AIProviderKind.allCases) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    .onChange(of: providerKind) { _, newKind in
                        if newKind != .custom {
                            baseURL = newKind.defaultBaseURL
                            model = newKind.defaultChatModel
                            embeddingModel = newKind.defaultEmbeddingModel
                        }
                        useAutoRouting = (newKind == .nvidiaNIM)
                    }

                    if providerKind == .nvidiaNIM {
                        Toggle("智能路由与自动降级", isOn: $useAutoRouting)
                    }
                }

                if providerKind == .nvidiaNIM && useAutoRouting {
                    Section {
                        LabeledContent("常规/记忆主力", value: "nemotron-3-ultra-550b")
                        LabeledContent("极速备用", value: "nemotron-3.5-bolt-e4b")
                        LabeledContent("超长上下文 (1M)", value: "kimi-k3.1-pro")
                        LabeledContent("多模态视觉", value: "nemotron-3.5-super-vl-120b")
                        LabeledContent("向量检索", value: "nemotron-3.5-embed-1b")
                    } header: {
                        Text("内置 NVIDIA NIM 路由策略")
                    } footer: {
                        Text("系统将按任务自动选择最合适的模型；当主模型不可用或限流时自动切换至备用模型，并在界面提示。")
                    }
                }

                Section {
                    TextField("Base URL", text: $baseURL)
                        .platformNoAutoCap()
                        .autocorrectionDisabled()
                        .platformKeyboard(.url)

                    SecureField("API Key (stored in Keychain)", text: $apiKey)
                        .platformNoAutoCap()
                        .autocorrectionDisabled()

                    HStack {
                        TextField("Default Chat Model", text: $model)
                            .platformNoAutoCap()
                            .autocorrectionDisabled()
                        if providerKind == .nvidiaNIM {
                            Menu("已验证列表") {
                                ForEach(NvidiaModelCatalog.verifiedAvailableChatModels, id: \.self) { m in
                                    Button {
                                        model = m
                                    } label: {
                                        HStack {
                                            Text(m)
                                            if model == m {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                            }
                            .font(.caption)
                        }
                    }

                    TextField("Embedding Model (optional)", text: $embeddingModel)
                        .platformNoAutoCap()
                        .autocorrectionDisabled()
                } header: {
                    Text("Endpoint Configuration")
                } footer: {
                    Text("API Key is encrypted in the iOS Keychain. Requests go directly from your device to the configured endpoint.")
                }

                Section {
                    Button("Save Configuration") {
                        aiService.updateConfig(currentConfig())
                        savedNotice = true
                        testStatus = nil
                    }

                    Button {
                        aiService.updateConfig(currentConfig())
                        Task {
                            isTesting = true
                            testStatus = nil
                            let result = await aiService.testConnection()
                            isTesting = false
                            switch result {
                            case .success(let reply):
                                testStatus = "Connected! Reply: \(reply)"
                            case .failure(let error):
                                testStatus = "Failed: \(error.localizedDescription)"
                            }
                        }
                    } label: {
                        HStack {
                            Text("Test Connection")
                            Spacer()
                            if isTesting {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isTesting)
                }

                if savedNotice {
                    Section {
                        Text("Configuration saved.")
                            .foregroundStyle(.green)
                    }
                }

                if let testStatus {
                    Section("Connection Test") {
                        Text(testStatus)
                            .foregroundStyle(testStatus.hasPrefix("Connected") ? .green : .red)
                            .font(.callout)
                    }
                }

                Section("开发调试") {
                    Button("查看 AI 运行日志") {
                        showingLogs = true
                    }
                    Button("清空全部本地 Memory", role: .destructive) {
                        memoryService.clearAllMemory()
                    }
                }
            }
            .navigationTitle("AI Settings")
            .sheet(isPresented: $showingLogs) {
                AILogViewerSheet()
            }
            .onAppear {
                providerKind = aiService.config.providerKind
                baseURL = aiService.config.baseURL
                apiKey = aiService.config.apiKey
                model = aiService.config.model
                embeddingModel = aiService.config.embeddingModel
                useAutoRouting = aiService.config.useAutoRouting
            }
            .platformScrollDismissesKeyboard()
            .platformKeyboardDoneToolbar()
        }
    }

    private func currentConfig() -> AIConfig {
        AIConfig(
            providerKind: providerKind,
            baseURL: baseURL,
            apiKey: apiKey,
            model: model,
            embeddingModel: embeddingModel,
            useAutoRouting: useAutoRouting
        )
    }
}

private struct AILogViewerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var logText = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(logText)
                    .font(.system(.caption2, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .textSelection(.enabled)
            }
            .navigationTitle("AI 运行日志")
            .platformInlineNavTitle()
            .toolbar {
                ToolbarItem(placement: .platformLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItemGroup(placement: .platformTrailing) {
                    Button("刷新") {
                        logText = AILogger.shared.readRecentLogs()
                    }
                    Button("清空", role: .destructive) {
                        AILogger.shared.clearLogs()
                        logText = AILogger.shared.readRecentLogs()
                    }
                }
            }
            .onAppear {
                logText = AILogger.shared.readRecentLogs()
            }
        }
    }
}
