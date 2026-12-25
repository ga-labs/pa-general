import SwiftUI

/// Swaps the admin's one-time code for this iPad's own access.
struct EnrollView: View {
    @Environment(AppModel.self) private var model
    @State private var code = ""
    @FocusState private var typing: Bool
    /// After it worked.
    var done: () -> Void = {}

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Image(systemName: "ipad.badge.checkmark").font(.system(size: 64)).foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("Enroll this iPad").font(.largeTitle.bold())
                Text("Type the 12-character code from your admin. It works once, and needs an internet connection.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                TextField("XXXX-XXXX-XXXX", text: $code)
                    .font(.system(.title, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .submitLabel(.go)
                    .focused($typing)
                    .onSubmit(enroll)
                    .padding()
                    .background(.quaternary, in: .rect(cornerRadius: 12))
                    .onTapGesture { typing = true }  // the edge of the box too
                    .accessibilityLabel("Enrollment code")
                if let problem = model.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                        .accessibilityIdentifier("problem")
                }
                Button(action: enroll) {
                    Group {
                        if model.isEnrolling { ProgressView() } else { Text("Enroll") }
                    }
                    .frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canEnroll)
            }
            .frame(maxWidth: 440)
            .padding(32)
            .frame(maxWidth: .infinity)
        }
        .onAppear {
            model.problem = nil
            typing = true
        }
    }

    private var canEnroll: Bool { AppModel.isComplete(code: code) && !model.isEnrolling }

    private func enroll() {
        guard canEnroll else { return }
        Task {
            if await model.enroll(code: code) { done() } else { typing = true }
        }
    }
}
