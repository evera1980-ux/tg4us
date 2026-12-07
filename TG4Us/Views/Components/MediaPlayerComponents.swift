import AVFoundation
import AVKit
import SwiftUI
#if os(iOS)
import QuickLook
#elseif os(macOS)
import AppKit
#endif

@MainActor
final class AudioPlaybackManager: ObservableObject {
    static let shared = AudioPlaybackManager()

    @Published var playingFileId: Int?
    @Published var isPlaying = false
    @Published var errorMessage: String?

    private var player: AVPlayer?
    private var endObserver: Any?

    func togglePlay(fileId: Int, url: URL) {
        errorMessage = nil

        if playingFileId == fileId, let player {
            if isPlaying {
                player.pause()
                isPlaying = false
            } else {
                player.play()
                isPlaying = true
            }
            return
        }

        stop()

        #if os(iOS)
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            errorMessage = "Audio session error: \(error.localizedDescription)"
        }
        #endif

        let item = AVPlayerItem(url: url)
        let newPlayer = AVPlayer(playerItem: item)
        self.player = newPlayer
        self.playingFileId = fileId
        self.isPlaying = true

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.stop()
            }
        }

        newPlayer.play()
    }

    func stop() {
        player?.pause()
        player = nil
        isPlaying = false
        playingFileId = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
    }
}

struct MessageMediaView: View {
    @EnvironmentObject var telegram: TelegramService
    @StateObject private var audioManager = AudioPlaybackManager.shared

    let media: MediaAttachment
    @State private var showFullScreenImage = false
    @State private var showVideoPlayer = false

    private var localURL: URL? {
        telegram.localFileURL(for: media.fileId)
    }

    private var progress: Double? {
        telegram.downloadProgress(for: media.fileId)
    }

    var body: some View {
        Group {
            switch media.kind {
            case .photo:
                photoView
            case .video:
                videoView
            case .audio, .voiceNote:
                audioView
            case .document:
                documentView
            }
        }
        .onAppear {
            if media.kind == .photo {
                telegram.requestFileDownload(fileId: media.fileId, priority: 16)
            }
        }
    }

    @ViewBuilder
    private var photoView: some View {
        #if os(macOS)
        let maxW: CGFloat = 540
        let maxH: CGFloat = 560
        #else
        let maxW: CGFloat = 330
        let maxH: CGFloat = 440
        #endif

        if let url = localURL, let platformImage = PlatformImageLoader.load(fromFile: url.path) {
            Image(platformImage: platformImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .frame(maxWidth: maxW, maxHeight: maxH)
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .onTapGesture {
                    showFullScreenImage = true
                }
                .sheet(isPresented: $showFullScreenImage) {
                    FullScreenImageSheet(image: platformImage)
                }
        } else {
            VStack(spacing: 8) {
                ProgressView()
                Text("Loading photo...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 260, height: 190)
            .background(Color.tertiaryFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    @ViewBuilder
    private var videoView: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let url = localURL {
                Button {
                    showVideoPlayer = true
                } label: {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.black.opacity(0.85))
                            .frame(width: 220, height: 130)
                        VStack(spacing: 6) {
                            Image(systemName: "play.circle.fill")
                                .font(.system(size: 38))
                                .foregroundStyle(.white)
                            Text(formatDuration(media.durationSeconds))
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.85))
                        }
                    }
                }
                .sheet(isPresented: $showVideoPlayer) {
                    VideoPlayerSheet(url: url, title: media.title ?? "Video")
                }
            } else {
                Button {
                    telegram.requestFileDownload(fileId: media.fileId, priority: 24)
                } label: {
                    HStack(spacing: 8) {
                        if let progress {
                            ProgressView(value: progress)
                                .frame(width: 24)
                            Text("Downloading \(Int(progress * 100))%")
                        } else {
                            Image(systemName: "arrow.down.circle.fill")
                            Text("Download Video (\(formatDuration(media.durationSeconds)))")
                        }
                    }
                    .font(.caption)
                    .padding(10)
                    .background(Color.blue.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    @ViewBuilder
    private var audioView: some View {
        let isThisPlaying = audioManager.playingFileId == media.fileId && audioManager.isPlaying
        HStack(spacing: 10) {
            if let url = localURL {
                Button {
                    audioManager.togglePlay(fileId: media.fileId, url: url)
                } label: {
                    Image(systemName: isThisPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                }
            } else {
                Button {
                    telegram.requestFileDownload(fileId: media.fileId, priority: 24)
                } label: {
                    if let progress {
                        ProgressView(value: progress)
                            .frame(width: 24)
                    } else {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.title2)
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(media.title ?? (media.kind == .voiceNote ? "语音消息" : "音频"))
                    .font(.caption.bold())
                    .lineLimit(1)
                Text(localURL == nil ? "点击下载并播放 · \(formatDuration(media.durationSeconds))" : formatDuration(media.durationSeconds))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.tertiaryFill, in: RoundedRectangle(cornerRadius: 10))
    }

    @State private var showDocumentPreview = false

    @ViewBuilder
    private var documentView: some View {
        HStack(spacing: 10) {
            if let url = localURL {
                Button {
                    #if os(macOS)
                    NSWorkspace.shared.open(url)
                    #else
                    showDocumentPreview = true
                    #endif
                } label: {
                    Image(systemName: "doc.text.fill")
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                }
                #if os(iOS)
                .sheet(isPresented: $showDocumentPreview) {
                    QuickLookPreviewSheet(url: url)
                }
                #endif
            } else {
                Button {
                    telegram.requestFileDownload(fileId: media.fileId, priority: 24)
                } label: {
                    if let progress {
                        ProgressView(value: progress)
                            .frame(width: 24)
                    } else {
                        Image(systemName: "arrow.down.doc.fill")
                            .font(.title2)
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(media.title ?? "文件")
                    .font(.caption.bold())
                    .lineLimit(1)
                Text(localURL == nil ? "点击下载文件" : "点击预览 / 打开")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.tertiaryFill, in: RoundedRectangle(cornerRadius: 10))
    }

    private func formatDuration(_ seconds: Int?) -> String {
        guard let s = seconds, s > 0 else { return "0:00" }
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

#if os(iOS)
private struct QuickLookPreviewSheet: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url)
    }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}
#endif

struct AvatarView: View {
    @EnvironmentObject var telegram: TelegramService
    let fileId: Int?
    let title: String
    let peerId: Int64
    var size: CGFloat = 44

    private static let telegramGradients: [(Color, Color)] = [
        // 0: Red
        (Color(red: 1.00, green: 0.53, blue: 0.37), Color(red: 1.00, green: 0.32, blue: 0.42)),
        // 1: Orange
        (Color(red: 1.00, green: 0.80, blue: 0.42), Color(red: 1.00, green: 0.66, blue: 0.36)),
        // 2: Violet
        (Color(red: 0.71, green: 0.58, blue: 0.98), Color(red: 0.42, green: 0.38, blue: 0.87)),
        // 3: Green
        (Color(red: 0.63, green: 0.87, blue: 0.49), Color(red: 0.33, green: 0.80, blue: 0.41)),
        // 4: Cyan
        (Color(red: 0.33, green: 0.93, blue: 0.84), Color(red: 0.16, green: 0.79, blue: 0.72)),
        // 5: Blue
        (Color(red: 0.45, green: 0.84, blue: 0.99), Color(red: 0.16, green: 0.62, blue: 0.95)),
        // 6: Pink
        (Color(red: 0.88, green: 0.64, blue: 0.95), Color(red: 0.84, green: 0.41, blue: 0.93))
    ]

    private var initials: String {
        let words = title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }
        if words.count >= 2,
           let first = words.first?.first,
           let last = words.last?.first {
            return "\(first)\(last)".uppercased()
        } else if let first = words.first?.first {
            return String(first).uppercased()
        }
        return "?"
    }

    private var gradientPair: (Color, Color) {
        let index = Int(abs(peerId) % Int64(Self.telegramGradients.count))
        return Self.telegramGradients[index]
    }

    var body: some View {
        Group {
            if let fileId,
               let url = telegram.localFileURL(for: fileId),
               let img = PlatformImageLoader.load(fromFile: url.path) {
                Image(platformImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(Circle())
            } else {
                let pair = gradientPair
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [pair.0, pair.1],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: size, height: size)
                    .overlay {
                        Text(initials)
                            .font(.system(size: size * (initials.count > 1 ? 0.36 : 0.42), weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                    }
            }
        }
        .onAppear {
            if let fileId {
                telegram.requestFileDownload(fileId: fileId, priority: 4)
            }
        }
    }
}

struct LinkedMessageText: View {
    let text: String
    var font: Font = .body

    var body: some View {
        Text(buildAttributedString(from: text))
            .font(font)
            .textSelection(.enabled)
    }

    private func buildAttributedString(from raw: String) -> AttributedString {
        var attr = AttributedString(raw)

        // Linkify URLs
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            let nsRange = NSRange(raw.startIndex..., in: raw)
            for match in detector.matches(in: raw, range: nsRange) {
                if let url = match.url,
                   let stringRange = Range(match.range, in: raw),
                   let attrRange = Range(stringRange, in: attr) {
                    attr[attrRange].link = url
                    attr[attrRange].foregroundColor = .blue
                    attr[attrRange].underlineStyle = .single
                }
            }
        }

        // Linkify @username mentions to t.me/username
        if let mentionRegex = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9_])@[A-Za-z0-9_]{3,}") {
            let nsRange = NSRange(raw.startIndex..., in: raw)
            for match in mentionRegex.matches(in: raw, range: nsRange) {
                if let stringRange = Range(match.range, in: raw),
                   let attrRange = Range(stringRange, in: attr) {
                    let handle = String(raw[stringRange].dropFirst())
                    if let url = URL(string: "https://t.me/\(handle)") {
                        attr[attrRange].link = url
                        attr[attrRange].foregroundColor = .blue
                    }
                }
            }
        }

        return attr
    }
}

private struct FullScreenImageSheet: View {
    @Environment(\.dismiss) private var dismiss
    let image: PlatformImage

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()

            Image(platformImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(16)

            Button {
                dismiss()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                    Text("关闭")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.22), in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(Color.white.opacity(0.28), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .padding(16)
        }
        #if os(macOS)
        .frame(minWidth: 680, minHeight: 540)
        #endif
    }
}

private struct VideoPlayerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let url: URL
    let title: String
    @State private var player: AVPlayer?

    var body: some View {
        NavigationStack {
            Group {
                if let player {
                    VideoPlayer(player: player)
                        .ignoresSafeArea()
                } else {
                    ProgressView()
                }
            }
            .navigationTitle(title)
            .platformInlineNavTitle()
            .toolbar {
                ToolbarItem(placement: .platformTrailing) {
                    Button("关闭") {
                        player?.pause()
                        dismiss()
                    }
                }
            }
            .onAppear {
                #if os(iOS)
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
                try? AVAudioSession.sharedInstance().setActive(true)
                #endif
                let avPlayer = AVPlayer(url: url)
                self.player = avPlayer
                avPlayer.play()
            }
            .onDisappear {
                player?.pause()
                player = nil
            }
        }
        #if os(macOS)
        .frame(minWidth: 640, minHeight: 440)
        #endif
    }
}
