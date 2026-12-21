import FaceUnlockCore
import SwiftUI

/// Main window, laid out like a System Settings pane.
struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var showEnroll = false
    @State private var showTest = false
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
                if model.faces.isEmpty {
                    HStack {
                        SettingsIcon(systemName: "person.crop.circle.badge.plus", color: .gray)
                        Text("No faces set up").foregroundStyle(.secondary)
                    }
                }
                ForEach(model.faces) { face in
                    HStack(spacing: 10) {
                        SettingsIcon(systemName: "faceid", color: .green)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(face.label)
                            Text("Added \(face.createdAt.formatted(date: .abbreviated, time: .omitted))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Remove…") { pendingRemoval = face }
                            .controlSize(.small)
                    }
                }
                HStack {
                    Spacer()
                    Button(model.faces.isEmpty ? "Set Up Face Unlock…" : "Add Another Face…") { showEnroll = true }
                        .disabled(!model.canEnroll)
                }
            } header: {
                Text("Faces")
            } footer: {
                Text("Add a face more than once, for example with and without glasses, to make recognition more reliable.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle(isOn: Binding(get: { model.sudoEnabled }, set: { model.setSudo($0) })) {
                    RowLabel(icon: "terminal", color: .gray, title: "sudo in Terminal",
                             subtitle: model.touchIDForSudo ? "Tried before Touch ID" : "Tried before your password")
                }
                .disabled(!model.moduleInstalled || model.faces.isEmpty || model.busy)

                Toggle(isOn: .constant(false)) {
                    RowLabel(icon: "lock", color: .blue, title: "Unlocking your Mac", subtitle: "Coming in a later version")
                }
                .disabled(true)
            } header: {
                Text("Use Face Unlock For")
            } footer: {
                Label("Face Unlock only adds a way in. If your face isn’t recognized within a few seconds, Touch ID and your password work as usual.",
                      systemImage: "lock.shield")
                    .font(.caption).foregroundStyle(.secondary)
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
                             subtitle: "Stops a printed photo from working")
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
            SettingsIcon(systemName: "faceid", color: .green, size: 64)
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
