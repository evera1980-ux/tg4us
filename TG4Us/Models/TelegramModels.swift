import Foundation
import TDLibKit

enum AuthStep: Equatable {
    case needsCredentials
    case connecting
    case waitPhoneNumber
    case waitCode(codeInfo: String?)
    case waitPassword(hint: String?)
    case ready
    case loggedOut
    case error(String)
}

enum ChatKind: String, CaseIterable, Equatable {
    case privateChat = "私聊"
    case group = "群组"
    case channel = "频道"
}

struct ChatFolderItem: Identifiable, Equatable {
    let id: Int
    let title: String
}

struct ForumTopicItem: Identifiable, Equatable {
    let id: Int
    let name: String
    let unreadCount: Int
    let isClosed: Bool
}

struct InlineButtonItem: Identifiable, Equatable {
    let id: String
    let text: String
    let callbackData: Data?
    let urlString: String?
}

struct ChatSummary: Identifiable, Equatable {
    let id: Int64
    var title: String
    var unreadCount: Int
    var lastMessagePreview: String
    var lastMessageDate: Foundation.Date?
    var order: Int64
    var kind: ChatKind
    var canSendMessages: Bool
    var avatarFileId: Int?
    var lastReadInboxMessageId: Int64 = 0
    var lastReadOutboxMessageId: Int64 = 0
    var isPinned: Bool = false
    var isMuted: Bool = false
    var isForum: Bool = false
    var draftText: String = ""
    var folderIds: Set<Int> = []

    var isChannelOrGroup: Bool {
        kind == .group || kind == .channel
    }
}

enum MediaKind: Equatable {
    case photo
    case video
    case audio
    case voiceNote
    case document
}

struct MediaAttachment: Equatable {
    let kind: MediaKind
    let fileId: Int
    let title: String?
    let durationSeconds: Int?
}

struct MessageItem: Identifiable, Equatable {
    let id: Int64
    let chatId: Int64
    var chatTitle: String
    let senderUserId: Int64?
    let senderName: String
    let senderAvatarFileId: Int?
    let replyToMessageId: Int64?
    let isOutgoing: Bool
    let date: Foundation.Date
    var text: String
    var contentTypeLabel: String
    var media: MediaAttachment?
    var reactions: [String] = []
    var isEdited: Bool = false
    var isPending: Bool = false
    var forumTopicId: Int? = nil
    var inlineButtons: [[InlineButtonItem]] = []

    var displayBody: String {
        if text.isEmpty {
            return "[\(contentTypeLabel)]"
        }
        return text
    }
}

struct MessageViewerItem: Identifiable, Equatable {
    let id: Int64
    let name: String
    let avatarFileId: Int?
    let viewDate: Foundation.Date
}

struct MessageJumpTarget: Equatable {
    let chatId: Int64
    let messageId: Int64
    let nonce = UUID()
}

enum TDLibContentFormatter {
    static func extract(from content: MessageContent) -> (text: String, typeLabel: String, media: MediaAttachment?) {
        switch content {
        case .messageText(let msgText):
            return (msgText.text.text, "Text", nil)

        case .messagePhoto(let photo):
            let largest = photo.photo.sizes.last?.photo
            let media = largest.map {
                MediaAttachment(kind: .photo, fileId: $0.id, title: nil, durationSeconds: nil)
            }
            return (photo.caption.text, "Photo", media)

        case .messageVideo(let video):
            let media = MediaAttachment(
                kind: .video,
                fileId: video.video.video.id,
                title: video.video.fileName,
                durationSeconds: video.video.duration
            )
            return (video.caption.text, "Video", media)

        case .messageDocument(let doc):
            let caption = doc.caption.text
            let fileName = doc.document.fileName
            let text = caption.isEmpty ? fileName : "\(fileName)\n\(caption)"
            let media = MediaAttachment(
                kind: .document,
                fileId: doc.document.document.id,
                title: fileName.isEmpty ? "文件" : fileName,
                durationSeconds: nil
            )
            return (text, "Document", media)

        case .messageVoiceNote(let voice):
            let media = MediaAttachment(
                kind: .voiceNote,
                fileId: voice.voiceNote.voice.id,
                title: "语音消息",
                durationSeconds: voice.voiceNote.duration
            )
            return (voice.caption.text, "Voice \(voice.voiceNote.duration)s", media)

        case .messageAudio(let audio):
            let title = audio.audio.title.isEmpty ? audio.audio.fileName : audio.audio.title
            let caption = audio.caption.text
            let media = MediaAttachment(
                kind: .audio,
                fileId: audio.audio.audio.id,
                title: title,
                durationSeconds: audio.audio.duration
            )
            return (caption.isEmpty ? title : "\(title)\n\(caption)", "Audio", media)

        case .messageVideoNote(let videoNote):
            let media = MediaAttachment(
                kind: .video,
                fileId: videoNote.videoNote.video.id,
                title: "视频消息",
                durationSeconds: videoNote.videoNote.duration
            )
            return ("", "Video Note \(videoNote.videoNote.duration)s", media)

        case .messageSticker(let sticker):
            return (sticker.sticker.emoji, "Sticker", nil)

        case .messageAnimation(let anim):
            return (anim.caption.text, "GIF", nil)

        case .messageLocation(let loc):
            return ("(\(loc.location.latitude), \(loc.location.longitude))", "Location", nil)

        case .messagePoll(let poll):
            return (poll.poll.question.text, "Poll", nil)

        case .messageCall(let call):
            return ("Duration: \(call.duration)s", "Call", nil)

        default:
            return ("", "Message", nil)
        }
    }
}
