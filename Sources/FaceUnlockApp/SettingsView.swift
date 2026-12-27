import FaceUnlockCore
import SwiftUI

/// Main window, laid out like a System Settings pane.
struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var showEnroll = false
    @State private var showTest = false
    @State private var showLockSetup = false
    @State private var pendingRemoval: FaceSummary?

    var body: some View {
        Form {
            Section {
                HeaderView()
            }

            if !model.helperInstalled || !model.moduleInstalled {
                Section {
                    WarningRow(title: "Finish installing Face Unlock",
                               detail: "Run “sudo ./Support/install.sh” from the project folder, then come back here.")
                }
            } else if !model.modelInstalled {
                Section {
                    WarningRow(title: "Face recognition model needed",
                               detail: "Face Unlock doesn’t include a model because of licensing. Choose one to install.") {
                        Button("Choose Model…") { model.installModel() }
                    }
                }
            }

            Section {
                FacesGrid(faces: model.faces, canAdd: model.canEnroll && !model.busy,
                          onAdd: { showEnroll = true }, onRemove: { pendingRemoval = $0 })
            } header: {
                Text("Faces")
            } footer: {
                SectionFooter("Add a face more than once, for example with and without glasses, to make recognition more reliable.")
            }

            Section {
                Toggle(isOn: Binding(get: { model.sudoEnabled }, set: { model.setSudo($0) })) {
                    RowLabel(icon: "terminal", color: .gray, title: "sudo in Terminal",
                             subtitle: model.touchIDForSudo ? "Tried before Touch ID" : "Tried before your password")
                }
                .disabled(!model.moduleInstalled || model.faces.isEmpty || model.busy)

                Toggle(isOn: Binding(get: { model.lockUnlockEnabled },
                                     set: { on in if on { showLockSetup = true } else { model.disableLockUnlock() } })) {
                    RowLabel(icon: "lock", color: .blue, title: "Unlocking your Mac",
                             subtitle: model.lockUnlockPaused != nil ? "Paused: the saved password didn’t work"
                                     : "Experimental · types your saved password after a match")
                }
                .disabled(model.faces.isEmpty || !model.modelInstalled || model.busy)
                if model.lockUnlockEnabled {
                    Picker(selection: Binding(get: { model.lockStartMode }, set: { model.setLockStartMode($0) })) {
                        Text("When the screen locks or wakes").tag(LockSettings.StartMode.onLock)
                        Text("When the screen wakes").tag(LockSettings.StartMode.onWake)
                        Text("Only when I touch the Mac").tag(LockSettings.StartMode.onTouch)
                    } label: {
                        RowLabel(icon: "camera.viewfinder", color: .teal, title: "Start scanning",
                                 subtitle: {
                                     switch model.lockStartMode {
                                     case .onLock: return "Locking with the power button or waking the Mac starts the camera"
                                     case .onWake: return "Waking the Mac starts the camera. After locking with the screen on, touch the Mac"
                                     case .onTouch: return "Move the mouse, tap the trackpad or press Shift to start"
                                     }
                                 }())
                    }
                    Picker(selection: Binding(get: { model.lockBadgeStyle }, set: { model.setLockBadgeStyle($0) })) {
                        Text("Notch").tag(LockSettings.BadgeStyle.notch)
                        Text("Center").tag(LockSettings.BadgeStyle.center)
                    } label: {
                        RowLabel(icon: "rectangle.topthird.inset.filled", color: .indigo, title: "Badge style",
                                 subtitle: "Where the lock screen shows that it’s looking for you")
                    }
                }
                if let missing = model.lockUnlockMissingPermission {
                    WarningRow(title: "Lock screen unlock needs \(missing) access",
                               detail: "The helper can’t ask for it while your Mac is locked. Allow it now.") {
                        Button("Set Up Again…") { showLockSetup = true }
                    }
                }
                if let reason = model.lockUnlockPaused {
                    WarningRow(title: "Lock screen unlock is paused", detail: reason) {
                        Button("Set Up Again…") { showLockSetup = true }
                    }
                }
            } header: {
                Text("Use Face Unlock For")
            } footer: {
                SectionFooter("Face Unlock only adds a way in. If your face isn’t recognized within a few seconds, Touch ID and your password work as usual.")
            }

            Section {
                Picker(selection: Binding(get: { model.strictness }, set: { model.setStrictness($0) })) {
                    Text("Relaxed").tag(FaceUnlockConfig.Strictness.relaxed)
                    Text("Standard").tag(FaceUnlockConfig.Strictness.standard)
                    Text("Strict").tag(FaceUnlockConfig.Strictness.strict)
                } label: {
                    RowLabel(icon: "slider.horizontal.3", color: .orange, title: "Matching",
                             subtitle: "Strict rejects look-alikes but may ask for Touch ID more often")
                }
                Toggle(isOn: Binding(get: { model.requireBlink }, set: { model.setRequireBlink($0) })) {
                    RowLabel(icon: "eye", color: .purple, title: "Require a blink",
                             subtitle: "Stops a photo of you from working")
                }
                if !model.requireBlink && model.lockUnlockEnabled {
                    WarningRow(title: "Blink check is off",
                               detail: "Without a blink, a photo of your face could unlock your Mac.") { EmptyView() }
                }
                HStack {
                    Spacer()
                    Button("Test Recognition…") { showTest = true }
                        .disabled(model.faces.isEmpty || !model.canEnroll)
                }
            } header: {
                Text("Recognition")
            }
            .disabled(model.busy || !model.helperInstalled)

            Section {
                Button {
                    model.openSecurityNotes()
                } label: {
                    RowLabel(icon: "exclamationmark.shield", color: .red, title: "About webcam security",
                             subtitle: "A webcam has no depth sensor, so a video of you could fool it.")
                }
                .buttonStyle(.plain)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 520, idealWidth: 560, minHeight: 600, idealHeight: 720)
        .navigationTitle("Face Unlock")
        .toolbar {
            if model.busy { ToolbarItem { ProgressView().controlSize(.small) } }
        }
        .sheet(isPresented: $showEnroll) { EnrollSheet() }
        .sheet(isPresented: $showTest) { TestSheet() }
        .sheet(isPresented: $showLockSetup, onDismiss: { model.refresh() }) { LockSetupSheet() }
        .confirmationDialog("Remove “\(pendingRemoval?.label ?? "")”?", isPresented: Binding(
            get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }), titleVisibility: .visible) {
            Button("Remove", role: .destructive) { if let f = pendingRemoval { model.remove(f) } }
        } message: {
            Text("You can set this face up again later.")
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: .faceUnlockRunTest)) { _ in showTest = true }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refresh() }
    }
}

private struct HeaderView: View {
    var body: some View {
        VStack(spacing: 10) {
            SettingsIcon(glyph: true, color: .green, size: 64)
            Text("Face Unlock").font(.title2).bold()
            Text("Use your Mac’s camera to approve requests with your face, alongside Touch ID and your password.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }
}

/// Fingerprint-style tiles, like the Touch ID pane in System Settings.
private struct FacesGrid: View {
    let faces: [FaceSummary]
    let canAdd: Bool
    let onAdd: () -> Void
    let onRemove: (FaceSummary) -> Void

    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 120), spacing: 12, alignment: .top)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
            ForEach(faces) { face in
                FaceTile(face: face) { onRemove(face) }
            }
            AddFaceTile(title: faces.isEmpty ? "Set Up Face Unlock" : "Add Face", action: onAdd)
                .disabled(!canAdd)
        }
        .padding(.vertical, 8)
    }
}

private struct FaceTile: View {
    let face: FaceSummary
    let onRemove: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
                Circle()
                    .fill(Color.green.gradient)
                    .frame(width: 64, height: 64)
                    .overlay(
                        FaceGlyph()
                            .frame(width: 36, height: 36)
                            .foregroundStyle(.white)
                    )
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color(nsColor: .darkGray))
                }
                .buttonStyle(.plain)
                .help("Remove “\(face.label)”")
                .offset(x: 4, y: -4)
                .opacity(hovering ? 1 : 0)
            }
            Text(face.label)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.tail)
            Text(face.createdAt.formatted(date: .abbreviated, time: .omitted))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
        .contextMenu { Button("Remove “\(face.label)”…", role: .destructive, action: onRemove) }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Remove", onRemove)
    }
}

private struct AddFaceTile: View {
    let title: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Circle()
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .foregroundStyle(.tertiary)
                    .frame(width: 64, height: 64)
                    .overlay(
                        Image(systemName: "plus")
                            .font(.system(size: 24, weight: .medium))
                            .foregroundStyle(isEnabled ? Color.accentColor : Color.secondary)
                    )
                Text(title)
                    .font(.callout)
                    .foregroundStyle(isEnabled ? .primary : .secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Section footer text, aligned with the rows above it like System Settings.
private struct SectionFooter: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct RowLabel: View {
    let icon: String
    let color: Color
    let title: String
    var subtitle: String? = nil

    var body: some View {
        HStack(spacing: 10) {
            SettingsIcon(systemName: icon, color: color)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

private struct WarningRow<Accessory: View>: View {
    let title: String
    let detail: String
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).bold()
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            accessory
        }
    }
}

extension WarningRow where Accessory == EmptyView {
    init(title: String, detail: String) {
        self.init(title: title, detail: detail) { EmptyView() }
    }
}
