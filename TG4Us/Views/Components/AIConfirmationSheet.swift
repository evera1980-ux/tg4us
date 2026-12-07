import SwiftUI

enum AITaskConfirmationMode: Identifiable {
    case syncMemory
    case summarizeChat

    var id: String {
        switch self {
        case .syncMemory: return "syncMemory"
        case .summarizeChat: return "summarizeChat"
        }
    }

    var title: String {
        switch self {
        case .syncMemory: return "确认同步记忆"
        case .summarizeChat: return "确认 AI 脉络总结"
        }
    }

    var iconName: String {
        switch self {
        case .syncMemory: return "brain.head.profile"
        case .summarizeChat: return "sparkles"
        }
    }

    var accentColor: Color {
        switch self {
        case .syncMemory: return .purple
        case .summarizeChat: return .blue
        }
    }

    var descriptionText: String {
        switch self {
        case .syncMemory:
            return "将当前会话中尚未处理的新消息按分片抽取为结构化工作记忆（事件状态机、演进时间线、人物档案与任务承诺），持久化写入本地数据库并更新断点水位线。之后可在「Memory」页进行追踪与跨群问答。"
        case .summarizeChat:
            return "对当前会话已加载的聊天记录进行一次性脉络梳理，生成核心总览、独立事件清单与群成员动态卡片，方便快速爬楼。此操作仅作即时展示，不会写入本地 Memory 数据库。"
        }
    }

    var confirmButtonTitle: String {
        switch self {
        case .syncMemory: return "确认并同步记忆"
        case .summarizeChat: return "确认并开始总结"
        }
    }
}

struct AIConfirmationSheet: View {
    @EnvironmentObject var memory: MemoryService
    @Environment(\.dismiss) private var dismiss

    let mode: AITaskConfirmationMode
    let chatId: Int64
    let chatTitle: String
    let messages: [MessageItem]
    let onConfirm: (AIExecutionOptions) -> Void

    @State private var options = AIExecutionOptions()

    private var photoCount: Int {
        messages.filter { $0.media?.kind == .photo }.count
    }

    private var audioCount: Int {
        messages.filter { $0.media?.kind == .audio || $0.media?.kind == .voiceNote }.count
    }

    private var videoCount: Int {
        messages.filter { $0.media?.kind == .video }.count
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: mode.iconName)
                            .font(.title2)
                            .foregroundStyle(mode.accentColor)
                            .padding(8)
                            .background(mode.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))

                        VStack(alignment: .leading, spacing: 6) {
                            Text("会话：\(chatTitle)")
                                .font(.headline)
                            Text(mode.descriptionText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)

                    LabeledContent("已加载消息数", value: "\(messages.count) 条")

                    if mode == .syncMemory {
                        Toggle(
                            "之后有新消息自动沉淀到 Memory",
                            isOn: Binding(
                                get: { memory.autoSyncChatIds.contains(chatId) },
                                set: { _ in memory.toggleAutoSync(chatId: chatId, chatTitle: chatTitle) }
                            )
                        )
                    }
                } header: {
                    Text("功能说明")
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("处理图片信息（检测到 \(photoCount) 张）", isOn: $options.includeImages)
                        Text("将已下载的图片压缩后交由多模态视觉模型（VLM）理解截图/图表内容。\n额外消耗：每张图约 +500~1,500 Tokens，单批耗时增加 2~5 秒。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)

                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("处理音频 / 语音信息（检测到 \(audioCount) 条）", isOn: $options.includeAudio)
                        Text("将音频标题、时长与附带文字说明纳入上下文。\n额外消耗：每条增加极少文本 Token（约 +50~150 Tokens），耗时基本无增加。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)

                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("处理视频信息（检测到 \(videoCount) 段）", isOn: $options.includeVideo)
                        Text("对已下载的视频抽取关键帧画面，交由多模态视觉模型识别内容。\n额外消耗：每段视频约 +1,000~2,500 Tokens，耗时明显增加（+5~15 秒），建议仅在必要时开启。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("特殊媒体处理选项（默认仅处理纯文本）")
                } footer: {
                    Text("纯文本模式速度最快、Token 消耗最低；开启图片或视频将自动路由至多模态视觉模型。")
                }

                Section {
                    Button {
                        let chosen = options
                        dismiss()
                        onConfirm(chosen)
                    } label: {
                        Text(mode.confirmButtonTitle)
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .navigationTitle(mode.title)
            .platformInlineNavTitle()
            .toolbar {
                ToolbarItem(placement: .platformLeading) {
                    Button("取消") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 500, minHeight: 520)
        #endif
    }
}
