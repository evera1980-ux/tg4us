import SwiftUI

struct AllMessagesStreamView: View {
    @EnvironmentObject var telegram: TelegramService

    var body: some View {
        NavigationStack {
            Group {
                if telegram.allRecentMessages.isEmpty {
                    ContentUnavailableView(
                        "Waiting for Messages",
                        systemImage: "tray",
                        description: Text("Incoming messages from all chats, groups, and channels will appear here in real time.")
                    )
                } else {
                    List(telegram.allRecentMessages) { msg in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(msg.chatTitle)
                                    .font(.caption.bold())
                                    .foregroundStyle(Color.accentColor)
                                    .lineLimit(1)

                                Text("·")
                                    .foregroundStyle(.secondary)

                                Text(msg.senderName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)

                                Spacer()

                                Text(msg.date, style: .time)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            Text(msg.displayBody)
                                .font(.subheadline)
                                .lineLimit(5)

                            if msg.contentTypeLabel != "Text" {
                                Text(msg.contentTypeLabel)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.tertiaryFill, in: Capsule())
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("Live Stream (\(telegram.allRecentMessages.count))")
        }
    }
}
