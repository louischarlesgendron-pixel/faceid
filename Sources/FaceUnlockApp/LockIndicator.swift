import AppKit
import SwiftUI

/// A small Face ID–style badge shown over the lock screen while a scan runs.
///
/// It's a borderless, non-activating panel that can't become key and ignores the mouse, so it
/// never takes focus from the password field and never gets in the way of Touch ID. It asks to be
/// visible without login and sits just above the lock screen's shield window. If macOS refuses to
/// draw it there, nothing else changes: the scan and unlock work the same.
final class LockIndicator {
    enum State { case scanning, matched, failed }

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private final class Model: ObservableObject {
        @Published var state: State = .scanning
    }

    private let model = Model()
    private var panel: Panel?
    private var hideWork: DispatchWorkItem?

    func show(_ state: State) {
        hideWork?.cancel()
        model.state = state
        let panel = self.panel ?? makePanel()
        self.panel = panel
        position(panel)
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.2; panel.animator().alphaValue = 1 }
        }
        if state != .scanning { hide(after: state == .matched ? 1.0 : 0.8) }
    }

    func hide(after delay: TimeInterval = 0) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let panel = self?.panel, panel.isVisible else { return }
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; panel.animator().alphaValue = 0 },
                                                 completionHandler: { panel.orderOut(nil) })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func makePanel() -> Panel {
        let panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 168, height: 132),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.canBecomeVisibleWithoutLogin = true
        panel.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: Badge(model: model))
        return panel
    }

    /// Centered horizontally, near the top, below the menu bar and notch.
    private func position(_ panel: Panel) {
        guard let screen = NSScreen.main else { return }
        let f = screen.frame
        let top = f.maxY - max(screen.safeAreaInsets.top, 24) - 36
        panel.setFrameOrigin(NSPoint(x: f.midX - panel.frame.width / 2, y: top - panel.frame.height))
    }

    private struct Badge: View {
        @ObservedObject var model: Model
        @State private var pulse = false

        var body: some View {
            VStack(spacing: 10) {
                ZStack {
                    switch model.state {
                    case .scanning:
                        Image(systemName: "faceid")
                            .symbolEffect(.pulse, options: .repeating)
                    case .matched:
                        Image(systemName: "checkmark.circle")
                            .foregroundStyle(.green)
                            .transition(.scale.combined(with: .opacity))
                    case .failed:
                        Image(systemName: "faceid")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 44, weight: .light))
                .frame(height: 50)
                Text(label).font(.callout.weight(.medium))
            }
            .foregroundStyle(.white)
            .frame(width: 168, height: 132)
            .background(Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .environment(\.colorScheme, .dark)
            .animation(.spring(duration: 0.35), value: model.state)
        }

        private var label: String {
            switch model.state {
            case .scanning: return "Looking for you…"
            case .matched: return "Unlocking"
            case .failed: return "Not recognized"
            }
        }
    }
}
