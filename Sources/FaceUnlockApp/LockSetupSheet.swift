import AVFoundation
import Combine
import SwiftUI

/// Opt-in setup for the experimental lock-screen unlock.
struct LockSetupSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    enum Step { case explain, password, permission, done }
    @State private var step: Step = .explain
    @State private var understood = false
    @State private var password = ""
    @State private var checking = false
    @State private var saveTask: Task<Void, Never>?
    @State private var error: String?
    @State private var accessibility = AccessibilityPermission.isGranted
    @State private var camera = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    private let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step {
                case .explain: explain
                case .password: passwordStep
                case .permission: permissionStep
                case .done: doneStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, 32)
            .padding(.top, 28)
            Divider()
            footer.padding(16)
        }
        .frame(width: 480, height: 540)
        .onReceive(poll) { _ in
            accessibility = AccessibilityPermission.isGranted
            camera = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        }
        .onDisappear {
            saveTask?.cancel()
            // Cancelled after the password step: don't leave the password in the Keychain
            // when nothing will use it.
            if step != .done && !LockAgentInstaller.isInstalled { LockKeychain.delete(user: model.user) }
        }
    }

    // MARK: Steps

    private var explain: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack { Spacer(); SettingsIcon(systemName: "lock.open", color: .blue, size: 64); Spacer() }
            Text("Unlock Your Mac with Your Face").font(.title2).bold().frame(maxWidth: .infinity)
            Text("Experimental").font(.caption).bold().foregroundStyle(.orange)
                .padding(.horizontal, 8).padding(.vertical, 2)
                .background(.orange.opacity(0.15), in: Capsule())
                .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 10) {
                Bullet("key", "Your Mac password is saved in your Keychain. After a face match, Face Unlock types it into the lock screen for you.")
                Bullet("exclamationmark.triangle", "A webcam can be fooled by a good video of you. Anyone who gets past the face check gets the same access as your password.")
                Bullet("touchid", "Touch ID, Apple Watch and typing your password keep working exactly as before. Face Unlock doesn’t change any macOS login settings.")
                Bullet("pause.circle", "If the saved password ever fails, Face Unlock pauses itself, so a changed password can’t lock you out.")
            }
            Toggle("I understand the risks", isOn: $understood)
                .toggleStyle(.checkbox)
                .padding(.top, 4)
        }
    }

    private var passwordStep: some View {
        VStack(spacing: 16) {
            SettingsIcon(systemName: "key.fill", color: .gray, size: 56)
            Text("Enter Your Mac Password").font(.title2).bold()
            Text("It’s checked against your account, then stored in your login Keychain. It never leaves this Mac.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Form {
                SecureField("Password", text: $password, prompt: Text("Password for \(model.user)"))
                    .onSubmit(savePassword)
            }
            .formStyle(.grouped).scrollDisabled(true).frame(height: 70)
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
        }
    }

    private var permissionStep: some View {
        VStack(spacing: 16) {
            SettingsIcon(systemName: "accessibility", color: .blue, size: 56)
            Text("Allow Camera and Typing").font(.title2).bold()
            Text("The lock screen helper is part of Face Unlock, so it uses the app’s permissions. It can’t ask for them while your Mac is locked, so allow both now.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Form {
                LabeledContent {
                    if camera {
                        Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button("Allow…") { requestCamera() }
                    }
                } label: {
                    Label("Camera", systemImage: "camera")
                }
                LabeledContent {
                    if accessibility {
                        Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button("Open Settings…") {
                            AccessibilityPermission.request()
                            AccessibilityPermission.openSettings()
                        }
                    }
                } label: {
                    Label("Accessibility (typing)", systemImage: "keyboard")
                }
            }
            .formStyle(.grouped).scrollDisabled(true).frame(height: 120)
            if let error { Text(error).font(.callout).foregroundStyle(.red).multilineTextAlignment(.center) }
        }
    }

    private var doneStep: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 72)).foregroundStyle(.white, .green)
                .symbolEffect(.bounce, value: step == .done)
            Text("Lock Screen Unlock Is On").font(.title2).bold()
            Text("Lock your Mac, wait a few seconds, then wake it and look at the camera. Blink once if “Require a blink” is on (the default). Touch ID and your password still work as usual.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
        }
        .padding(.top, 40)
    }

    // MARK: Footer

    @ViewBuilder private var footer: some View {
        HStack {
            if step != .done { Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction) }
            Spacer()
            switch step {
            case .explain:
                Button("Continue") { withAnimation(.smooth) { step = .password } }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(!understood)
            case .password:
                if checking { ProgressView().controlSize(.small) }
                Button("Continue", action: savePassword)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty || checking)
            case .permission:
                Button("Turn On") { turnOn() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(!accessibility || !camera || checking)
            case .done:
                Button("Done") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: Actions

    private func savePassword() {
        guard !password.isEmpty else { return }
        checking = true; error = nil
        let user = model.user, pw = password
        saveTask = Task.detached {
            let ok = PasswordCheck.verify(user: user, password: pw)
            await MainActor.run {
                checking = false
                guard !Task.isCancelled else { return }   // the sheet was closed while checking
                guard ok else { error = "That password isn’t correct."; return }
                do {
                    try LockKeychain.save(pw, user: user)
                    password = ""
                    withAnimation(.smooth) { step = .permission }
                } catch { self.error = error.localizedDescription }
            }
        }
    }

    private func requestCamera() {
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            Task { camera = await AVCaptureDevice.requestAccess(for: .video) }
        } else {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
        }
    }

    private func turnOn() {
        checking = true; error = nil
        Task {
            defer { checking = false }
            do {
                try await model.enableLockUnlock()
                withAnimation(.smooth) { step = .done }
            } catch let e as Privileged.Failure where e.isUserCancel {
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct Bullet: View {
    let icon: String
    let text: String
    init(_ icon: String, _ text: String) { self.icon = icon; self.text = text }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 18)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}
