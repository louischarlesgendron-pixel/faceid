import AppKit
import SwiftUI
import os

/// The badge shown over the lock screen while a scan runs.
///
/// Two styles. Notch (the default) is a black shape that grows out of the camera notch, like a
/// Dynamic Island: a pulsing face mark while scanning, a green check on a match, a shake on a
/// miss. On a Mac without a notch it hangs from the top edge the same way. Center is the older
/// rounded badge near the top of the screen.
///
/// The panel is borderless, non-activating, can't become key and ignores the mouse, so it never
/// takes focus from the password field or gets in the way of Touch ID. The lock screen lives in
/// its own space on macOS 26 and later, so the panel is moved into a private SkyLight space
/// above it. If macOS refuses, nothing else changes: the scan and unlock work the same.
final class LockIndicator {
    enum State { case scanning, matched, failed }

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    final class Model: ObservableObject {
        @Published var state: State = .scanning
        @Published var expanded = false
        @Published var shake: CGFloat = 0
        @Published var style: LockSettings.BadgeStyle = .notch
        @Published var notch = CGSize(width: 180, height: 32)
    }

    static let spring = Animation.spring(response: 0.35, dampingFraction: 0.8)
    private static let panelSize = NSSize(width: 480, height: 150)

    private let model = Model()
    private var panel: Panel?
    private var hideWork: DispatchWorkItem?

    func show(_ state: State) {
        hideWork?.cancel()
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let appearing = !panel.isVisible
        if appearing {
            model.style = LockSettings.badgeStyle
            position(panel)
            model.expanded = false
            model.state = state
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            // Grow out of the notch on the next frame, so the collapsed size is drawn first.
            DispatchQueue.main.async { withAnimation(Self.spring) { self.model.expanded = true } }
        } else {
            withAnimation(Self.spring) { model.state = state; model.expanded = true }
        }
        switch state {
        case .scanning: break
        case .matched: hide(after: 1.0)
        case .failed:
            shake()
            hide(after: 0.9)
        }
    }

    /// Create the panel and its space now, before any lock: windows made later may be blocked.
    func prepare() {
        if panel == nil { panel = makePanel() }
    }

    /// Collapse back into the notch (or fade, for the center style), then remove the panel.
    func hide(after delay: TimeInterval = 0) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible else { return }
            withAnimation(Self.spring) { self.model.expanded = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                NSAnimationContext.runAnimationGroup({ $0.duration = 0.15; panel.animator().alphaValue = 0 },
                                                     completionHandler: { panel.orderOut(nil) })
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func shake() {
        for (i, x) in [10.0, -8, 6, -4, 0].enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06 * Double(i)) {
                withAnimation(.spring(response: 0.08, dampingFraction: 0.5)) { self.model.shake = x }
            }
        }
    }

    private func makePanel() -> Panel {
        let panel = Panel(contentRect: NSRect(origin: .zero, size: Self.panelSize),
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
        panel.contentView = NSHostingView(rootView: BadgeView(model: model))
        // The window needs a number before it can join the space.
        panel.orderFrontRegardless()
        panel.orderOut(nil)
        LockScreenSpace.shared.add(panel)
        return panel
    }

    /// The built-in display (the one with the notch), else the main display.
    private static var screen: NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main
    }

    /// Top-center of the screen, flush with its top edge. The notch size comes from the areas
    /// macOS reports on either side of the camera housing.
    private func position(_ panel: Panel) {
        guard let screen = Self.screen else { return }
        let f = screen.frame
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
           screen.safeAreaInsets.top > 0, right.minX > left.maxX {
            model.notch = CGSize(width: right.minX - left.maxX, height: screen.safeAreaInsets.top)
        } else {
            model.notch = CGSize(width: 150, height: 26)   // a small tab hanging from the top edge
        }
        panel.setFrame(NSRect(x: f.midX - Self.panelSize.width / 2, y: f.maxY - Self.panelSize.height,
                              width: Self.panelSize.width, height: Self.panelSize.height), display: false)
    }

    private struct BadgeView: View {
        @ObservedObject var model: Model
        var body: some View {
            Group {
                switch model.style {
                case .notch: NotchBadge(model: model)
                case .center: CenterBadge(model: model)
                }
            }
            .frame(width: LockIndicator.panelSize.width, height: LockIndicator.panelSize.height, alignment: .top)
            .environment(\.colorScheme, .dark)
        }
    }

    /// The black shape that grows out of the notch.
    private struct NotchBadge: View {
        @ObservedObject var model: Model
        private let wing: CGFloat = 92

        var body: some View {
            let notch = model.notch
            let width = model.expanded ? notch.width + 2 * wing : notch.width
            let height = model.expanded ? notch.height + (model.state == .matched ? 8 : 0) : notch.height
            ZStack {
                NotchShape(bottomRadius: model.expanded ? 16 : 8)
                    .fill(.black)
                HStack(spacing: 0) {
                    leading.frame(width: wing, alignment: .center)
                    Spacer(minLength: notch.width)   // keep the camera area clear
                    trailing
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(width: wing, alignment: .center)
                }
                .frame(height: notch.height)
                .frame(maxHeight: .infinity, alignment: .top)
                .opacity(model.expanded ? 1 : 0)
            }
            .frame(width: width, height: height)
            .offset(x: model.shake)
            .animation(LockIndicator.spring, value: model.expanded)
            .animation(LockIndicator.spring, value: model.state)
        }

        @ViewBuilder private var leading: some View {
            switch model.state {
            case .scanning:
                FaceGlyph(ticks: 20, lineScale: 1.2)
                    .frame(width: 20, height: 20)
                    .foregroundStyle(.white)
                    .phaseAnimator([1.0, 0.4]) { content, phase in content.opacity(phase) }
                        animation: { _ in .easeInOut(duration: 0.7) }
                    .transition(.scale.combined(with: .opacity))
            case .matched:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white, .green)
                    .transition(.scale.combined(with: .opacity))
            case .failed:
                FaceGlyph(ticks: 20, lineScale: 1.2)
                    .frame(width: 20, height: 20)
                    .foregroundStyle(.white.opacity(0.5))
                    .transition(.opacity)
            }
        }

        @ViewBuilder private var trailing: some View {
            switch model.state {
            case .scanning:
                Text("Face Unlock").foregroundStyle(.white.opacity(0.6))
            case .matched:
                Text("Unlocked").foregroundStyle(.green)
            case .failed:
                Text("Not recognized").foregroundStyle(.orange)
            }
        }
    }

    /// The older rounded badge near the top of the screen.
    private struct CenterBadge: View {
        @ObservedObject var model: Model
        var body: some View {
            VStack(spacing: 10) {
                ZStack {
                    switch model.state {
                    case .scanning:
                        FaceGlyph(lineScale: 0.9)
                            .frame(width: 48, height: 48)
                            .phaseAnimator([1.0, 0.45]) { content, phase in content.opacity(phase) }
                                animation: { _ in .easeInOut(duration: 0.8) }
                    case .matched:
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 44, weight: .light))
                            .foregroundStyle(.green)
                            .transition(.scale.combined(with: .opacity))
                    case .failed:
                        FaceGlyph(lineScale: 0.9)
                            .frame(width: 48, height: 48)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(height: 50)
                Text(label).font(.callout.weight(.medium))
            }
            .foregroundStyle(.white)
            .frame(width: 168, height: 132)
            .background(Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .offset(x: model.shake)
            .padding(.top, 40)
            .opacity(model.expanded ? 1 : 0)
            .scaleEffect(model.expanded ? 1 : 0.9, anchor: .top)
            .animation(LockIndicator.spring, value: model.expanded)
            .animation(LockIndicator.spring, value: model.state)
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

/// Flush with the top edge, with small outward flares at the top corners (so it melts into the
/// screen edge like the notch does) and rounded bottom corners.
private struct NotchShape: Shape {
    var bottomRadius: CGFloat
    var flare: CGFloat = 6

    var animatableData: CGFloat {
        get { bottomRadius }
        set { bottomRadius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let f = min(flare, rect.width / 4)
        let r = min(bottomRadius, rect.height - f, (rect.width - 2 * f) / 2)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.minX + f, y: rect.minY + f), control: CGPoint(x: rect.minX + f, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + f, y: rect.maxY - r))
        p.addQuadCurve(to: CGPoint(x: rect.minX + f + r, y: rect.maxY), control: CGPoint(x: rect.minX + f, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - f - r, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - f, y: rect.maxY - r), control: CGPoint(x: rect.maxX - f, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - f, y: rect.minY + f))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.maxX - f, y: rect.minY))
        p.closeSubpath()
        return p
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
