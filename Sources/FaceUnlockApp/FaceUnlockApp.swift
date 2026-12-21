import AppKit
import SwiftUI


struct FaceUnlockApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("Face Unlock", id: "settings") {
            SettingsView()
                .environmentObject(model)
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 560, height: 720)

        MenuBarExtra {
            MenuContent().environmentObject(model)
        } label: {
            Image(nsImage: FaceGlyph.menuBarImage(dimmed: !model.sudoEnabled))
        }
    }
}

private struct MenuContent: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(model.sudoEnabled ? "Face Unlock: On for sudo" : "Face Unlock: Off")
        Text(model.faces.isEmpty ? "No faces set up" : "\(model.faces.count) face\(model.faces.count == 1 ? "" : "s") set up")
        Divider()
        Button("Test Recognition…") {
            show()
            NotificationCenter.default.post(name: .faceUnlockRunTest, object: nil)
        }
        .disabled(model.faces.isEmpty)
        Button("Face Unlock Settings…") { show() }
            .keyboardShortcut(",")
        Divider()
        Button("Quit Face Unlock") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func show() {
        openWindow(id: "settings")
        NSApp.activate(ignoringOtherApps: true)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.applicationIconImage = AppIcon.render()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// Draws the app icon at launch so the repo needs no binary assets.
enum AppIcon {
    static func render(size: CGFloat = 512) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let inset = rect.insetBy(dx: size * 0.1, dy: size * 0.1)
            let path = NSBezierPath(roundedRect: inset, xRadius: size * 0.18, yRadius: size * 0.18)
            NSGradient(colors: [NSColor(red: 0.30, green: 0.85, blue: 0.45, alpha: 1),
                                NSColor(red: 0.10, green: 0.62, blue: 0.30, alpha: 1)])?.draw(in: path, angle: -90)
            // The glyph's geometry is y-down; flip this square so it draws upright.
            let side = size * 0.56
            NSGraphicsContext.saveGraphicsState()
            let flip = NSAffineTransform()
            flip.translateX(by: rect.midX - side / 2, yBy: rect.midY + side / 2)
            flip.scaleX(by: 1, yBy: -1)
            flip.concat()
            NSColor.white.set()
            FaceGlyphGeometry(side: side, origin: .zero, ticks: 28, lineScale: 1).drawWithAppKit()
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
    }
}
