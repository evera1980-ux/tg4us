import Foundation

enum TranscriptBuilder {
    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        return df
    }()

    static func formatLine(for msg: MessageItem) -> String {
        let time = dateFormatter.string(from: msg.date)
        let uidPart = msg.senderUserId.map { "(uid:\($0))" } ?? ""
        let replyPart = msg.replyToMessageId.map { " [reply_to:\($0)]" } ?? ""
        let meTag = msg.isOutgoing ? "[ME] " : ""
        return "[\(time)] [msg:\(msg.id)]\(replyPart) \(meTag)\(msg.senderName)\(uidPart): \(msg.displayBody)"
    }

    static func build(from messages: [MessageItem], maxMessages: Int = 80) -> String {
        messages.suffix(maxMessages).map { formatLine(for: $0) }.joined(separator: "\n")
    }

    /// Splits messages into manageable chunks bounded by both message count and character budget.
    static func chunkMessages(
        _ messages: [MessageItem],
        maxCount: Int = 30,
        maxChars: Int = 8_000
    ) -> [[MessageItem]] {
        guard !messages.isEmpty else { return [] }
        var chunks: [[MessageItem]] = []
        var currentChunk: [MessageItem] = []
        var currentChars = 0

        for msg in messages {
            let lineLen = formatLine(for: msg).count + 1
            if !currentChunk.isEmpty && (currentChunk.count >= maxCount || currentChars + lineLen > maxChars) {
                chunks.append(currentChunk)
                currentChunk = []
                currentChars = 0
            }
            currentChunk.append(msg)
            currentChars += lineLen
        }

        if !currentChunk.isEmpty {
            chunks.append(currentChunk)
        }
        return chunks
    }

    /// Builds a transcript and extracts up to `maxImages` compressed JPEG data URLs for VLM calls.
    static func buildWithImages(
        from messages: [MessageItem],
        options: AIExecutionOptions = AIExecutionOptions(includeImages: true, includeAudio: false, includeVideo: false),
        fileURLResolver: ((Int) -> URL?)?,
        maxImages: Int = 3
    ) -> (transcript: String, imageDataURLs: [String]) {
        var lines: [String] = []
        var imageURLs: [String] = []

        for msg in messages {
            var line = formatLine(for: msg)
            if let media = msg.media {
                switch media.kind {
                case .photo:
                    if options.includeImages,
                       imageURLs.count < maxImages,
                       let fileURL = fileURLResolver?(media.fileId),
                       let dataURL = ImageCompressor.compressedJPEGDataURL(from: fileURL) {
                        imageURLs.append(dataURL)
                        line += " [附带图片#\(imageURLs.count)]"
                    }
                case .video:
                    if options.includeVideo {
                        if imageURLs.count < maxImages,
                           let fileURL = fileURLResolver?(media.fileId),
                           let dataURL = ImageCompressor.extractVideoKeyframeJPEGDataURL(from: fileURL) {
                            imageURLs.append(dataURL)
                            line += " [视频关键帧#\(imageURLs.count)]"
                        } else {
                            line += " [视频元数据:\(media.title ?? "Video") \(media.durationSeconds ?? 0)s]"
                        }
                    }
                case .audio, .voiceNote:
                    if options.includeAudio {
                        line += " [音频信息:\(media.title ?? "Voice") 时长\(media.durationSeconds ?? 0)s]"
                    }
                case .document:
                    break
                }
            }
            lines.append(line)
        }

        return (lines.joined(separator: "\n"), imageURLs)
    }
}
