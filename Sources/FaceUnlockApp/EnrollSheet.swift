import FaceUnlockCore
import SwiftUI

struct EnrollSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var capture = CaptureController(mode: .enroll)

    enum Phase { case intro, scanning, naming, saving, saved }
    @State private var phase: Phase = .intro
    @State private var name = ""
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 32)
                .padding(.top, 28)
            Divider()
            footer
                .padding(16)
        }
        .frame(width: 460, height: 560)
        .onChange(of: capture.finished) { _, finished in
            if finished { withAnimation(.smooth) { phase = .naming } }
        }
        .onDisappear { capture.stop() }
        .onAppear { name = model.faces.isEmpty ? "My Face" : "Alternate Appearance" }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .intro:
            VStack(spacing: 18) {
                Spacer()
                Image(systemName: "faceid")
                    .font(.system(size: 88, weight: .thin))
                    .foregroundStyle(.green)
                    .symbolRenderingMode(.hierarchical)
                Text("Set Up Face Unlock").font(.title).bold()
                Text("Position your face in the circle, then move your head slowly to complete it. Good, even lighting works best.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Label("Touch ID and your password always keep working.", systemImage: "lock.shield")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
                Spacer()
            }
        case .scanning, .naming, .saving, .saved:
            VStack(spacing: 20) {
                Text(title).font(.title2).bold()
                    .contentTransition(.opacity)
                ScannerView(capture: capture)
                if phase == .scanning {
                    Text(capture.hint.text)
                        .foregroundStyle(capture.hint == .cameraDenied ? .red : .secondary)
                        .multilineTextAlignment(.center)
                        .frame(height: 44)
                        .animation(.easeInOut, value: capture.hint)
                } else if phase == .naming || phase == .saving {
                    Form {
                        TextField("Name", text: $name, prompt: Text("My Face"))
                    }
                    .formStyle(.grouped)
                    .scrollDisabled(true)
                    .frame(height: 70)
                    if let error { Text(error).font(.callout).foregroundStyle(.red) }
                } else {
                    Text("Your face can now approve sudo when Face Unlock is turned on.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var title: String {
        switch phase {
        case .scanning: return "Scanning…"
        case .naming, .saving: return "Face Captured"
        case .saved: return "Face Unlock Is Set Up"
        case .intro: return ""
        }
    }

    @ViewBuilder private var footer: some View {
        HStack {
            if phase != .saved {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Spacer()
            switch phase {
            case .intro:
                Button("Get Started") {
                    withAnimation(.smooth) { phase = .scanning }
                    Task { await capture.start(devFallback: model.devEmbedderAllowed) }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            case .scanning:
                ProgressView().controlSize(.small)
            case .naming, .saving:
                Button("Save Face") { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(phase == .saving || name.trimmingCharacters(in: .whitespaces).isEmpty)
            case .saved:
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private func save() {
        phase = .saving
        error = nil
        let result = capture.result()
        let payload = EnrollmentPayload(label: name.trimmingCharacters(in: .whitespaces),
                                        embedder: capture.embedderID, embeddings: result.embeddings)
        Task {
            do {
                try await model.save(payload)
                withAnimation(.smooth) { phase = .saved }
            } catch let e as Privileged.Failure where e.isUserCancel {
                phase = .naming
            } catch {
                self.error = error.localizedDescription
                phase = .naming
            }
        }
    }
}
