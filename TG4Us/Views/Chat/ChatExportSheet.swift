import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

enum ChatExportFormat: String, CaseIterable, Identifiable {
    case markdown = "Markdown (.md)"
    case json = "JSON (.json)"
    case plainText = "纯文本 (.txt)"

    var id: String { rawValue }

    var fileExtension: String {
        switch self {
        case .markdown: return "md"
        case .json: return "json"
        case .plainText: return "txt"
        }
    }

    var contentType: UTType {
        switch self {
        case .markdown, .plainText: return .plainText
        case .json: return .json
        }
    }
}

struct ChatExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText, .json] }
    static var writableContentTypes: [UTType] { [.plainText, .json] }

    var text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        if let data = configuration.file.regularFileContents,
           let str = String(data: data, encoding: .utf8) {
            text = str
        } else {
            text = ""
        }
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let data = text.data(using: .utf8) ?? Data()
        return FileWrapper(regularFileWithContents: data)
    }
}

enum ChatExporter {
    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let displayDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return df
    }()

    private struct ExportEnvelope: Encodable {
        struct ExportMessage: Encodable {
            let id: Int64
            let date: String
            let senderUserId: Int64?
            let senderName: String
            let replyToMessageId: Int64?
            let isOutgoing: Bool
            let contentType: String
            let text: String
        }

        let chatId: Int64
        let chatTitle: String
        let exportedAt: String
        let messageCount: Int
        let messages: [ExportMessage]
    }

    static func generateContent(
        chatId: Int64,
        chatTitle: String,
        messages: [MessageItem],
        format: ChatExportFormat
    ) -> String {
        let nowStr = displayDateFormatter.string(from: Foundation.Date())

        switch format {
        case .markdown:
            var lines: [String] = [
                "# \(chatTitle)",
                "",
                "- 导出时间：\(nowStr)",
                "- 消息总数：\(messages.count) 条",
                "",
                "---",
                ""
            ]
            for msg in messages {
                let ts = displayDateFormatter.string(from: msg.date)
                let uid = msg.senderUserId.map { " (`uid:\($0)`)" } ?? ""
                let reply = msg.replyToMessageId.map { " ↩︎ 回复 `msg:\($0)`" } ?? ""
                let body = msg.displayBody.replacingOccurrences(of: "\n", with: "\n  ")
                lines.append("- **[\(ts)] \(msg.senderName)**\(uid)\(reply)：\n  \(body)")
            }
            return lines.joined(separator: "\n")

        case .plainText:
            var lines: [String] = [
                "会话：\(chatTitle)",
                "导出时间：\(nowStr)（共 \(messages.count) 条）",
                String(repeating: "=", count: 40)
            ]
            for msg in messages {
                let ts = displayDateFormatter.string(from: msg.date)
                let reply = msg.replyToMessageId.map { " [回复:\($0)]" } ?? ""
                lines.append("[\(ts)] \(msg.senderName)\(reply): \(msg.displayBody)")
            }
            return lines.joined(separator: "\n")

        case .json:
            let envelope = ExportEnvelope(
                chatId: chatId,
                chatTitle: chatTitle,
                exportedAt: isoFormatter.string(from: Foundation.Date()),
                messageCount: messages.count,
                messages: messages.map { msg in
                    ExportEnvelope.ExportMessage(
                        id: msg.id,
                        date: isoFormatter.string(from: msg.date),
                        senderUserId: msg.senderUserId,
                        senderName: msg.senderName,
                        replyToMessageId: msg.replyToMessageId,
                        isOutgoing: msg.isOutgoing,
                        contentType: msg.contentTypeLabel,
                        text: msg.displayBody
                    )
                }
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(envelope),
               let json = String(data: data, encoding: .utf8) {
                return json
            }
            return "{}"
        }
    }
}

struct ChatExportSheet: View {
    @EnvironmentObject var telegram: TelegramService
    @Environment(\.dismiss) private var dismiss

    let chatId: Int64
    let chatTitle: String

    private var messages: [MessageItem] {
        telegram.messagesByChat[chatId] ?? []
    }

    @State private var format: ChatExportFormat = .markdown
    @State private var exportedText = ""
    @State private var previewText = ""
    @State private var isGenerating = false
    @State private var isShowingFileExporter = false
    @State private var statusBanner: String?

    private var safeFilename: String {
        let sanitized = chatTitle
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = sanitized.isEmpty ? "chat_\(chatId)" : sanitized
        return "\(base).\(format.fileExtension)"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("导出设置") {
                    LabeledContent("会话名称", value: chatTitle)
                    LabeledContent("已加载消息", value: "\(messages.count) 条")
                    Picker("导出格式", selection: $format) {
                        ForEach(ChatExportFormat.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                }

                Section("操作") {
                    Button {
                        #if os(macOS)
                        Task { await presentMacSavePanel() }
                        #else
                        isShowingFileExporter = true
                        #endif
                    } label: {
                        Label("选择路径并保存 (\(safeFilename))", systemImage: "folder.badge.plus")
                    }
                    .disabled(exportedText.isEmpty || isGenerating)

                    Button {
                        copyToClipboard(exportedText)
                        statusBanner = "已复制全部 \(messages.count) 条消息到剪贴板。"
                    } label: {
                        Label("复制全部内容", systemImage: "doc.on.doc")
                    }
                    .disabled(exportedText.isEmpty || isGenerating)

                    #if os(iOS)
                    if !exportedText.isEmpty {
                        ShareLink(item: exportedText, subject: Text(chatTitle)) {
                            Label("系统分享 / 发送", systemImage: "square.and.arrow.up")
                        }
                    }
                    #endif
                }

                if let statusBanner {
                    Section {
                        Text(statusBanner)
                            .font(.callout)
                            .foregroundStyle(.green)
                    }
                }

                Section("内容预览（前 1500 字）") {
                    if isGenerating {
                        ProgressView("正在生成预览...")
                    } else {
                        Text(previewText)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
            .navigationTitle("导出聊天记录")
            .platformInlineNavTitle()
            .toolbar {
                ToolbarItem(placement: .platformLeading) {
                    Button("关闭") { dismiss() }
                }
            }
            #if os(iOS)
            .fileExporter(
                isPresented: $isShowingFileExporter,
                document: ChatExportDocument(text: exportedText),
                contentType: format.contentType,
                defaultFilename: safeFilename
            ) { result in
                switch result {
                case .success(let url):
                    statusBanner = "已成功导出到：\(url.lastPathComponent)"
                case .failure(let error):
                    statusBanner = "导出失败：\(error.localizedDescription)"
                }
            }
            #endif
            .task(id: format) {
                await rebuildExportAsync()
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 540)
        #endif
    }

    private func rebuildExportAsync() async {
        isGenerating = true
        let currentMessages = messages
        let currentChatId = chatId
        let currentTitle = chatTitle
        let currentFormat = format

        let text = await Task.detached(priority: .userInitiated) {
            ChatExporter.generateContent(
                chatId: currentChatId,
                chatTitle: currentTitle,
                messages: currentMessages,
                format: currentFormat
            )
        }.value

        exportedText = text
        previewText = String(text.prefix(1500))
        isGenerating = false
    }

    private func copyToClipboard(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }

    #if os(macOS)
    @MainActor
    private func presentMacSavePanel() async {
        let panel = NSSavePanel()
        panel.title = "选择导出路径"
        panel.nameFieldStringValue = safeFilename
        panel.allowedContentTypes = format == .json ? [.json] : [.plainText]
        panel.allowsOtherFileTypes = true
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false

        let response = await panel.begin()
        guard response == .OK, let url = panel.url else { return }
        do {
            try exportedText.write(to: url, atomically: true, encoding: .utf8)
            statusBanner = "已保存到：\(url.path)"
        } catch {
            statusBanner = "保存失败：\(error.localizedDescription)"
        }
    }
    #endif
}
