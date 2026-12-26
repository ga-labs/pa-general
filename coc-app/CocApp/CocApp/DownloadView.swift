import CocCore
import SwiftUI

struct DownloadView: View {
    let locations: [String]
    @State var model: DownloadModel
    /// With the package id of the COC to show.
    let open: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var typing: Bool

    var body: some View {
        NavigationStack {
            Form {
                switch model.step {
                case .typing, .downloading: entry
                case .alreadyHere(let package): alreadyHere(package)
                case .confirming(let package, let submitted): confirmation(package, submitted)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .onDisappear(perform: model.back)
    }

    private var title: String {
        switch model.step {
        case .typing, .downloading: "Download an Order"
        case .alreadyHere: "Already on This iPad"
        case .confirming(_, submitted: nil): "Is this the right order?"
        case .confirming: "Already Submitted"
        }
    }

    @ViewBuilder private var entry: some View {
        Section {
            if locations.count > 1 {
                Picker("Location", selection: $model.location) {
                    ForEach(locations, id: \.self) { Text($0.uppercased()) }
                }
                .disabled(model.step == .downloading)
            } else {
                LabeledContent("Location", value: model.location.uppercased())
            }
            // not disabled while downloading: that would put the keyboard away for good
            LabeledContent("Order") {
                TextField("Order number or id", text: $model.typed)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .submitLabel(.go)
                    .focused($typing)
                    .onSubmit(find)
            }
        } footer: {
            problem
        }
        .onAppear { typing = true }
        Section {
            Button(action: find) {
                if model.step == .downloading {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Downloading…")
                    }
                } else {
                    Text("Find order")
                }
            }
            .mainButtonRow()
            .disabled(model.typed.isEmpty || model.step == .downloading)
        }
    }

    @ViewBuilder private func alreadyHere(_ package: CocPackage) -> some View {
        let sent = model.lastSent(package)
        if let sent { submittedWarning("on \(sent.formatted(date: .abbreviated, time: .shortened))") }
        OrderSummary(package: package)
        Section {
            Button("Open it") { finish(package.packageId) }.bold()
        } footer: {
            if package.isArchived { Text("It is in the archive.") }
        }
        Section {
            Button(sent == nil ? "Download a fresh copy" : "Yes, download it again", role: .destructive, action: model.fetch)
        } footer: {
            Text((package.sendStatus.isDone ? "" : "The copy on this iPad has not been sent. It stays here. ")
                + (sent == nil ? Self.startsBlank : Self.startsBlank + " " + Self.sendingAgain))
        }
        Section { Button("Choose another order", action: model.back) }
    }

    @ViewBuilder private func confirmation(_ package: CocPackage, _ submitted: SubmittedCOC?) -> some View {
        if let submitted { submittedWarning("(completed \(submitted.completed))") }
        OrderSummary(package: package)
        if submitted == nil {
            Section { Button("Yes, save it on this iPad", action: save).mainButtonRow() }
        }
        Section {
            if submitted != nil { Button("Yes, download it again", role: .destructive, action: save) }
            Button("No, choose another order", action: model.back)
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                if submitted != nil { Text(Self.startsBlank + " " + Self.sendingAgain) }
                problem
            }
        }
    }

    private static let startsBlank = "A fresh copy starts with what is in QBench now. Signatures, and whatever QBench doesn't keep, start blank."
    private static let sendingAgain = "Sending it attaches another PDF to the order, and overwrites the values in QBench."

    private func submittedWarning(_ when: String) -> some View {
        Section {
            Label("This order was already completed and submitted \(when). Are you sure you want to download it again?",
                  systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }

    private func save() {
        if let id = model.confirm() { finish(id) }
    }

    @ViewBuilder private var problem: some View {
        if let problem = model.problem {
            Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.callout)
        }
    }

    private func find() {
        model.find()
        Task {
            await model.finished()
            if model.step == .typing { typing = true }  // to correct it
        }
    }

    private func finish(_ packageId: String) {
        dismiss()
        open(packageId)
    }
}

extension SubmittedCOC {
    /// By the clock where it was signed.
    var completed: String {
        var style = Date.FormatStyle(date: .abbreviated, time: .shortened)
        style.timeZone = .gmt
        return completedAt.formatted(style)
    }
}

/// What tells one order from another.
struct OrderSummary: View {
    let package: CocPackage

    var body: some View {
        Section {
            LabeledContent("Order", value: package.title)
            LabeledContent("Customer", value: package.customerName)
            LabeledContent("Samples", value: "\(package.document.samples.count)")
            LabeledContent("Date received", value: package.document.order["date_received"] ?? "Not set")
            LabeledContent("Location", value: package.location?.uppercased() ?? "")
        }
    }
}
