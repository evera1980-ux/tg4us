import SwiftUI

struct MemorySyncControlSheet: View {
    @EnvironmentObject var memory: MemoryService
    @Environment(\.dismiss) private var dismiss

    let chatId: Int64
    let chatTitle: String
    let onStartNewSync: () -> Void

    private var statusLabel: String {
        if !memory.isSyncing { return "空闲 / 已完成" }
        return memory.isPaused ? "已暂停（断点已保存）" : "正在提取中"
    }

    private var statusColor: Color {
        if !memory.isSyncing { return .secondary }
        return memory.isPaused ? .orange : .blue
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("提取状态") {
                    LabeledContent("目标会话", value: memory.currentSyncChatTitle ?? chatTitle)
                    HStack {
                        Text("运行状态")
                        Spacer()
                        Text(statusLabel)
                            .font(.subheadline.bold())
                            .foregroundStyle(statusColor)
                    }

                    if memory.totalChunksCount > 0 {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressView(
                                value: Double(memory.currentChunkIndex),
                                total: Double(max(memory.totalChunksCount, 1))
                            )
                            HStack {
                                Text("批次进度：\(memory.currentChunkIndex) / \(memory.totalChunksCount)")
                                Spacer()
                                Text("断点 msg_id: \(memory.currentWatermarkMsgId)")
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }

                    if let progressText = memory.syncProgressText {
                        Text(progressText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    HStack {
                        Label("新增 \(memory.lastSyncCreatedCount)", systemImage: "plus.circle.fill")
                            .foregroundStyle(.green)
                        Spacer()
                        Label("更新 \(memory.lastSyncUpdatedCount)", systemImage: "arrow.triangle.2.circlepath")
                            .foregroundStyle(.blue)
                    }
                    .font(.subheadline)
                }

                if let banner = memory.activeModelBanner {
                    Section("当前模型调用") {
                        ModelBannerView(banner: banner)
                    }
                }

                Section("控制操作") {
                    if memory.isSyncing {
                        if memory.isPaused {
                            Button {
                                memory.resumeSync()
                            } label: {
                                Label("继续提取", systemImage: "play.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.green)
                        } else {
                            Button {
                                memory.pauseSync()
                            } label: {
                                Label("暂停提取", systemImage: "pause.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                        }

                        Button(role: .destructive) {
                            memory.cancelSync()
                        } label: {
                            Label("停止提取（保留已完成批次）", systemImage: "stop.fill")
                                .frame(maxWidth: .infinity)
                        }
                    } else {
                        Button {
                            dismiss()
                            onStartNewSync()
                        } label: {
                            Label("开始记忆提取", systemImage: "play.circle.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }

                Section {
                    Toggle(
                        "允许此会话写入长期 Memory",
                        isOn: Binding(
                            get: { memory.enabledChatIds.contains(chatId) },
                            set: { _ in memory.toggleChatMemory(chatId: chatId, chatTitle: chatTitle) }
                        )
                    )

                    Toggle(
                        "有新消息时自动沉淀到 Memory",
                        isOn: Binding(
                            get: { memory.autoSyncChatIds.contains(chatId) },
                            set: { _ in memory.toggleAutoSync(chatId: chatId, chatTitle: chatTitle) }
                        )
                    )
                } header: {
                    Text("会话设置")
                } footer: {
                    Text("开启「自动沉淀」后，当该会话收到新消息时会在后台自动防抖合并并增量更新 Memory，之后无需再手动点击同步。暂停或停止均不会丢失已保存断点。")
                }
            }
            .navigationTitle("记忆提取设置")
            .platformInlineNavTitle()
            .toolbar {
                ToolbarItem(placement: .platformTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 500)
        #endif
    }
}
