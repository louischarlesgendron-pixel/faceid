import FaceUnlockCore
import SwiftUI

struct TestSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var capture = CaptureController(mode: .test)
    @State private var result: ScoreResult?
    @State private var checking = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 20) {
                Text(heading).font(.title2).bold()
                if let result {
                    ResultView(result: result)
                        .transition(.scale(scale: 0.9).combined(with: .opacity))
                } else {
                    ScannerView(capture: capture)
                    Text(checking ? "Comparing…" : capture.hint.text)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(height: 44)
                }
                if let error { Text(error).font(.callout).foregroundStyle(.red).multilineTextAlignment(.center) }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 32)
            .padding(.top, 28)
            Divider()
            HStack {
                if result != nil {
                    Button("Try Again") { restart() }
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
            .padding(16)
        }
        .frame(width: 460, height: 520)
        .task { await capture.start(devFallback: model.devEmbedderAllowed) }
        .onChange(of: capture.finished) { _, finished in if finished { check() } }
        .onDisappear { capture.stop() }
    }

    private var heading: String {
        guard let result else { return "Test Recognition" }
        return result.wouldUnlock ? "Recognized" : "Not Recognized"
    }

    private func check() {
        checking = true
        let r = capture.result()
        let probe = ProbePayload(embedder: capture.embedderID, embeddings: r.embeddings, blinked: r.blinked)
        Task {
            defer { checking = false }
            do { let s = try await model.score(probe); withAnimation(.smooth) { result = s } }
            catch let e as Privileged.Failure where e.isUserCancel { dismiss() }
            catch { self.error = error.localizedDescription }
        }
    }

    private func restart() {
        // A fresh sheet is simplest: the capture controller is single-use.
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            NotificationCenter.default.post(name: .faceUnlockRunTest, object: nil)
        }
    }
}

private struct ResultView: View {
    let result: ScoreResult

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: result.wouldUnlock ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.system(size: 84))
                .foregroundStyle(.white, result.wouldUnlock ? .green : .red)
                .symbolEffect(.bounce, value: result.wouldUnlock)
            Form {
                LabeledContent("Match") {
                    Gauge(value: Double(max(0, result.bestScore)), in: 0...1) {
                        EmptyView()
                    } currentValueLabel: {
                        Text(result.bestScore, format: .percent.precision(.fractionLength(0)))
                    }
                    .gaugeStyle(.accessoryLinearCapacity)
                    .tint(result.bestScore >= result.threshold ? .green : .orange)
                    .frame(width: 160)
                }
                LabeledContent("Needed", value: result.threshold, format: .percent.precision(.fractionLength(0)))
                if result.blinkRequired {
                    LabeledContent("Blink") {
                        Label(result.blinked ? "Detected" : "Not detected",
                              systemImage: result.blinked ? "eye" : "eye.slash")
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .frame(height: result.blinkRequired ? 170 : 130)
        }
    }
}

extension Notification.Name {
    static let faceUnlockRunTest = Notification.Name("faceUnlockRunTest")
}
