import SwiftUI

#if os(iOS)
import UIKit
public typealias PlatformImage = UIImage
#elseif os(macOS)
import AppKit
public typealias PlatformImage = NSImage
#endif

extension Image {
    init(platformImage: PlatformImage) {
        #if os(iOS)
        self.init(uiImage: platformImage)
        #elseif os(macOS)
        self.init(nsImage: platformImage)
        #endif
    }
}

enum PlatformImageLoader {
    static func load(fromFile path: String) -> PlatformImage? {
        #if os(iOS)
        return UIImage(contentsOfFile: path)
        #elseif os(macOS)
        return NSImage(contentsOfFile: path)
        #endif
    }
}

enum TelegramTheme {
    static let brandBlue = Color(red: 0.20, green: 0.56, blue: 0.93)

    static let chatWallpaper = LinearGradient(
        colors: [
            Color(red: 0.80, green: 0.88, blue: 0.74),
            Color(red: 0.69, green: 0.82, blue: 0.69),
            Color(red: 0.77, green: 0.86, blue: 0.72)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static var outgoingBubble: Color {
        #if os(iOS)
        Color(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.17, green: 0.32, blue: 0.47, alpha: 1)
            : UIColor(red: 0.93, green: 1.00, blue: 0.87, alpha: 1)
        })
        #elseif os(macOS)
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.17, green: 0.32, blue: 0.47, alpha: 1)
            : NSColor(red: 0.93, green: 1.00, blue: 0.87, alpha: 1)
        })
        #endif
    }

    static var incomingBubble: Color {
        #if os(iOS)
        Color(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.13, green: 0.18, blue: 0.23, alpha: 1)
            : UIColor.white
        })
        #elseif os(macOS)
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.13, green: 0.18, blue: 0.23, alpha: 1)
            : NSColor.white
        })
        #endif
    }
}

extension Color {
    static var secondaryFill: Color {
        #if os(iOS)
        Color(.secondarySystemBackground)
        #elseif os(macOS)
        Color(nsColor: .controlBackgroundColor)
        #endif
    }

    static var tertiaryFill: Color {
        #if os(iOS)
        Color(.tertiarySystemFill)
        #elseif os(macOS)
        Color(nsColor: .quaternaryLabelColor).opacity(0.25)
        #endif
    }
}

extension ToolbarItemPlacement {
    static var platformTrailing: ToolbarItemPlacement {
        #if os(iOS)
        .topBarTrailing
        #else
        .automatic
        #endif
    }

    static var platformLeading: ToolbarItemPlacement {
        #if os(iOS)
        .topBarLeading
        #else
        .cancellationAction
        #endif
    }
}

enum PlatformKeyboardKind {
    case url
    case phone
    case number
}

extension View {
    @ViewBuilder
    func platformNoAutoCap() -> some View {
        #if os(iOS)
        self.textInputAutocapitalization(.never)
        #else
        self
        #endif
    }

    @ViewBuilder
    func platformKeyboard(_ kind: PlatformKeyboardKind) -> some View {
        #if os(iOS)
        switch kind {
        case .url: self.keyboardType(.URL)
        case .phone: self.keyboardType(.phonePad)
        case .number: self.keyboardType(.numberPad)
        }
        #else
        self
        #endif
    }

    @ViewBuilder
    func platformInlineNavTitle() -> some View {
        #if os(iOS)
        self.navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    @ViewBuilder
    func platformScrollDismissesKeyboard() -> some View {
        #if os(iOS)
        self.scrollDismissesKeyboard(.interactively)
        #else
        self
        #endif
    }

    @ViewBuilder
    func platformKeyboardDoneToolbar() -> some View {
        #if os(iOS)
        self.toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") {
                    hideKeyboard()
                }
            }
        }
        #else
        self
        #endif
    }
}

func hideKeyboard() {
    #if os(iOS)
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    #endif
}
