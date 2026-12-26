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
                case .confirming(let package): confirmation(package)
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
        case .confirming: "Is this the right order?"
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
            .disabled(model.typed.isEmpty || model.step == .downloading)
        }
    }

    @ViewBuilder private func alreadyHere(_ package: CocPackage) -> some View {
        OrderSummary(package: package)
        Section {
            Button("Open it") { finish(package.packageId) }.bold()
        }
        Section {
            Button("Download a fresh copy", role: !package.sendStatus.isDone ? .destructive : nil, action: model.fetch)
        } footer: {
            Text(package.isArchived ? "The copy on this iPad was sent, and is in the archive. A fresh copy starts blank."
                : package.sendStatus.isDone
                ? "The copy on this iPad was sent, and stays here. A fresh copy starts blank."
                : "The copy on this iPad has not been sent. It stays here, but a fresh copy starts blank: nothing filled in or signed is carried over.")
        }
        Section { Button("Choose another order", action: model.back) }
    }

    @ViewBuilder private func confirmation(_ package: CocPackage) -> some View {
        OrderSummary(package: package)
        Section {
            Button("Yes, save it on this iPad") {
                if let id = model.confirm() { finish(id) }
            }
            .bold()
            Button("No, choose another order", action: model.back)
        } footer: {
            problem
        }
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
