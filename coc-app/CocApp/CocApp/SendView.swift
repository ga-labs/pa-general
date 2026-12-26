import CocCore
import SwiftUI

/// "Review before sending", the sending, and how it went.
struct SendView: View {
    let model: SendModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                switch model.step {
                case .checking:
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Checking what is in QBench…")
                    }
                case .review(let attempt): review(attempt)
                case .sending:
                    Section {
                        ProgressView(value: model.progress) {
                            HStack(spacing: 12) {
                                ProgressView()  // moves while the PDF is on its way
                                Text("Sending…")
                            }
                            .padding(.bottom, 4)
                        }
                        .padding(.vertical, 8)
                    } footer: {
                        Text("Keep the app open until this is done.")
                    }
                case .finished(let attempt): result(attempt)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                switch model.step {
                case .checking, .review: ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                case .sending: ToolbarItem(placement: .cancellationAction) { EmptyView() }
                case .finished: ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
            }
        }
        .interactiveDismissDisabled(model.isSending)
        .task { await model.check() }
    }

    private var title: String {
        switch model.step {
        case .checking, .review: "Review Before Sending"
        case .sending, .finished: "Send to QBench"
        }
    }

    // MARK: before

    @ViewBuilder private func review(_ attempt: Attempt) -> some View {
        switch attempt.result {
        case .refused: refused(attempt)
        case .interrupted:
            Section {
                Label(attempt.stopReason, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                Button("Try Again") { Task { await model.check() } }
            } footer: {
                Text("Nothing was sent.")
            }
        default:
            Section("\(model.package.title), \(model.package.customerName)") { counts(attempt.toDo) }
            lines("Changed in QBench", attempt.conflicts, "These were changed in QBench after the download. QBench keeps its values.")
            lines("Can't Be Sent", attempt.errors, "The rest is sent, but without the PDF. Tell the admin.")
            Section { Button("Send", systemImage: "paperplane.fill", action: start).mainButtonRow() }
        }
    }

    @ViewBuilder private func counts(_ done: Attempt.Done) -> some View {
        LabeledContent("Order details", value: "\(done.orderFields)")
        LabeledContent("Samples with changes", value: "\(done.samplesUpdated)")
        LabeledContent("New samples", value: "\(done.samplesCreated)")
        LabeledContent("New tests", value: "\(done.testsCreated)")
        LabeledContent("PDF of the COC", value: model.package.sync.pdf?.attachedAt != nil ? "On the order" : done.pdfAttached == nil ? "Not yet" : "1")
    }

    private func start() {
        Task {
            let app = UIApplication.shared
            // locked, the COC can't be saved
            app.isIdleTimerDisabled = true
            // a little time to finish when somebody switches to another app
            var task = UIBackgroundTaskIdentifier.invalid
            func end() {
                app.endBackgroundTask(task)
                task = .invalid
            }
            task = app.beginBackgroundTask { MainActor.assumeIsolated { end() } }
            await model.start()
            end()
            app.isIdleTimerDisabled = false
        }
    }

    // MARK: after

    @ViewBuilder private func result(_ attempt: Attempt) -> some View {
        switch attempt.result {
        case .sent, .sentWithConflicts:
            Section {
                Label(attempt.result == .sent ? "Sent. Everything is in QBench, and the PDF is on the order."
                    : "Sent, except for what was changed in QBench. The PDF is on the order.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(attempt.result == .sent ? Color.accentColor : .orange)
            }
            Section("Sent") { counts(attempt.done) }
            lines("Changed in QBench", attempt.conflicts, "QBench keeps its values. If this COC's value is the right one, correct it in QBench.")
        case .partial, .interrupted:
            Section {
                Label(attempt.result == .partial ? "Not everything could be sent." : "The sending stopped. \(attempt.stopReason)",
                      systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                Button("Try Again") { Task { await model.check() } }
            } footer: {
                Text("What was sent so far is in QBench. Sending again finishes the rest, and sends nothing twice.")
            }
            lines("QBench Turned Down", attempt.errors, "If this stays, tell the admin.")
            lines("Changed in QBench", attempt.conflicts, "QBench keeps its values.")
        case .refused: refused(attempt)
        }
    }

    private func refused(_ attempt: Attempt) -> some View {
        Section {
            ForEach(attempt.problems, id: \.self) { problem in
                Label(model.package.readable(problem) + ".", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
        } header: {
            Text("This COC can't be sent")
        } footer: {
            Text("Nothing was sent.")
        }
    }

    @ViewBuilder private func lines(_ title: String, _ lines: [String], _ footer: String) -> some View {
        if !lines.isEmpty {
            Section {
                ForEach(lines, id: \.self) { Text(model.package.readable($0)) }
            } header: {
                Text(title)
            } footer: {
                Text(footer)
            }
        }
    }
}

/// On the COC itself: what the last send left.
struct SentLines: View {
    let package: CocPackage

    var body: some View {
        let lines = package.leftBySend
        if !lines.isEmpty {
            Section(package.sendStatus.isDone ? "Not Overwritten in QBench" : "Not Sent") {
                ForEach(lines, id: \.self) { Text($0) }
            }
        }
    }
}
