import AppKit
import SwiftUI
import os

/// A small Face ID–style badge shown over the lock screen while a scan runs.
///
/// It's a borderless, non-activating panel that can't become key and ignores the mouse, so it
/// never takes focus from the password field and never gets in the way of Touch ID. It asks to be
/// visible without login. A normal window level isn't enough on macOS 26 and later: the lock
/// screen lives in its own space, so the panel is moved into a private SkyLight space with an
/// absolute level above it. If macOS refuses, nothing else changes: the scan and unlock work
/// the same.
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

    /// Create the panel and its space now, before any lock: windows made later may be blocked.
    func prepare() {
        if panel == nil { panel = makePanel() }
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
        // The window needs a number before it can join the space.
        panel.orderFrontRegardless()
        panel.orderOut(nil)
        LockScreenSpace.shared.add(panel)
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
                        FaceGlyph(lineScale: 0.9)
                            .frame(width: 48, height: 48)
                            .opacity(pulse ? 0.45 : 1)
                            .animation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: pulse)
                            .onAppear { pulse = true }
                    case .matched:
                        Image(systemName: "checkmark.circle")
                            .foregroundStyle(.green)
                            .transition(.scale.combined(with: .opacity))
                    case .failed:
                        FaceGlyph(lineScale: 0.9)
                            .frame(width: 48, height: 48)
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

/// A private SkyLight space that sits above the lock screen. Loaded with dlsym so a missing
/// symbol on a future macOS only means no badge, never a crash.
private final class LockScreenSpace {
    static let shared = LockScreenSpace()

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias SpaceCreate = @convention(c) (Int32, Int32, CFDictionary?) -> UInt64
    private typealias SetLevel = @convention(c) (Int32, UInt64, Int32) -> Int32
    private typealias ShowSpaces = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddWindows = @convention(c) (Int32, UInt64, CFArray, Int32) -> Int32

    private let log = Logger(subsystem: "dev.faceid.FaceUnlock", category: "lockagent")
    private var connection: Int32 = 0
    private var space: UInt64 = 0
    private var addWindows: AddWindows?

    private init() {
        guard let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let main = dlsym(h, "SLSMainConnectionID"), let create = dlsym(h, "SLSSpaceCreate"),
              let level = dlsym(h, "SLSSpaceSetAbsoluteLevel"), let show = dlsym(h, "SLSShowSpaces"),
              let add = dlsym(h, "SLSSpaceAddWindowsAndRemoveFromSpaces") else {
            log.error("lock screen badge: SkyLight space functions not found")
            return
        }
        connection = unsafeBitCast(main, to: MainConnection.self)()
        space = unsafeBitCast(create, to: SpaceCreate.self)(connection, 1, nil)
        _ = unsafeBitCast(level, to: SetLevel.self)(connection, space, 400)
        _ = unsafeBitCast(show, to: ShowSpaces.self)(connection, [NSNumber(value: space)] as CFArray)
        addWindows = unsafeBitCast(add, to: AddWindows.self)
        log.notice("lock screen badge: space \(self.space, privacy: .public) ready")
    }

    func add(_ window: NSWindow) {
        guard let addWindows, space != 0, window.windowNumber > 0 else { return }
        _ = addWindows(connection, space, [NSNumber(value: window.windowNumber)] as CFArray, 7)
    }
}
