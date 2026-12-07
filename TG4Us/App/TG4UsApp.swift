import SwiftUI
#if os(macOS)
import AppKit
#endif

@main
struct TG4UsApp: App {
    @StateObject private var telegramService = TelegramService()
    @StateObject private var aiService = ChatAnalysisService()
    @StateObject private var memoryService = MemoryService()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(telegramService)
                .environmentObject(aiService)
                .environmentObject(memoryService)
                #if os(macOS)
                .frame(minWidth: 860, minHeight: 600)
                .background(MacWindowConfigurator())
                #endif
        }
        #if os(macOS)
        .windowStyle(.hiddenTitleBar)
        #endif
    }
}

#if os(macOS)
private struct MacWindowConfigurator: NSViewRepresentable {
    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                context.coordinator.attach(to: window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            if let window = nsView.window {
                context.coordinator.attach(to: window)
            }
        }
    }

    final class Coordinator: NSObject {
        private weak var window: NSWindow?
        private var lastNormalFrame: NSRect?
        private var observers: [NSObjectProtocol] = []

        deinit {
            observers.forEach { NotificationCenter.default.removeObserver($0) }
        }

        func attach(to window: NSWindow) {
            if self.window !== window {
                observers.forEach { NotificationCenter.default.removeObserver($0) }
                observers.removeAll()
                self.window = window

                window.styleMask.insert([.closable, .miniaturizable, .resizable])
                window.collectionBehavior.insert(.fullScreenPrimary)
                if let appIcon = Bundle.main.image(forResource: "AppIcon") {
                    NSApp.applicationIconImage = appIcon
                }

                if !window.styleMask.contains(.fullScreen) && !window.isZoomed {
                    lastNormalFrame = window.frame
                }

                let nc = NotificationCenter.default
                observers.append(nc.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: window, queue: .main) { [weak self, weak window] _ in
                    guard let self, let window else { return }
                    if !window.styleMask.contains(.fullScreen) {
                        self.lastNormalFrame = window.frame
                    }
                })
                observers.append(nc.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main) { [weak self, weak window] _ in
                    guard let self, let window else { return }
                    self.bindZoomButton(on: window)
                })
                observers.append(nc.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self, weak window] _ in
                    guard let self, let window else { return }
                    self.bindZoomButton(on: window)
                    if let saved = self.lastNormalFrame, window.frame != saved {
                        window.setFrame(saved, display: true, animate: false)
                    }
                })
                observers.append(nc.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self, weak window] _ in
                    guard let self, let window else { return }
                    if !window.styleMask.contains(.fullScreen) && !window.isZoomed && !self.isNearlyMaximized(window) {
                        self.lastNormalFrame = window.frame
                    }
                })
            }

            bindZoomButton(on: window)
        }

        private func bindZoomButton(on window: NSWindow) {
            guard let zoomButton = window.standardWindowButton(.zoomButton) else { return }
            zoomButton.isEnabled = true
            zoomButton.target = self
            zoomButton.action = #selector(handleGreenButton(_:))
        }

        private func isNearlyMaximized(_ window: NSWindow) -> Bool {
            guard let visible = window.screen?.visibleFrame else { return false }
            return abs(window.frame.width - visible.width) < 4 && abs(window.frame.height - visible.height) < 4
        }

        @objc private func handleGreenButton(_ sender: Any?) {
            guard let window else { return }
            let optionHeld = NSApp.currentEvent?.modifierFlags.contains(.option) ?? false

            if optionHeld {
                if window.styleMask.contains(.fullScreen) {
                    window.toggleFullScreen(nil)
                } else if window.isZoomed || isNearlyMaximized(window), let saved = lastNormalFrame {
                    window.setFrame(saved, display: true, animate: true)
                } else {
                    lastNormalFrame = window.frame
                    if let visible = window.screen?.visibleFrame {
                        window.setFrame(visible, display: true, animate: true)
                    } else {
                        window.zoom(nil)
                    }
                }
                return
            }

            if window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            } else if isNearlyMaximized(window), let saved = lastNormalFrame {
                window.setFrame(saved, display: true, animate: true)
            } else {
                lastNormalFrame = window.frame
                window.toggleFullScreen(nil)
            }
        }
    }
}
#endif
