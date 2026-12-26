import CocCore
import SwiftUI

/// The customer's contact for this order, or none.
struct ContactRow: View {
    let label: String
    let isEditable: Bool
    @Binding var package: CocPackage
    /// Set when it was signed: asks whether to change it.
    var ask: (() -> Void)?
    @State private var isChoosing = false

    var body: some View {
        if isEditable, let ask {
            LockedRow(label: label, value: package.chosenContact?.fullName ?? "None", ask: ask)
        } else if isEditable && !contacts.isEmpty {
            Button { isChoosing = true } label: { content.contentShape(Rectangle()) }
                .foregroundStyle(.primary)
                .sheet(isPresented: $isChoosing) { ContactPicker(contacts: contacts, chosen: $package.state.contactId) }
        } else {
            content
        }
    }

    private var contacts: [Contact] { package.document.order.customer.contacts }

    private var content: some View {
        LabeledContent(label) {
            VStack(alignment: .trailing, spacing: 4) {
                Text(package.chosenContact?.fullName ?? "None")
                    .foregroundStyle(isEditable && !contacts.isEmpty ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                Text(note).font(.footnote).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.trailing)
        }
    }

    private var note: String {
        if let contact = package.chosenContact { return contact.details }
        if let current = package.downloadedContact { return "The order keeps the contact it has in QBench: \(current.fullName)" }
        return (contacts.isEmpty ? "This customer has no contacts in QBench. " : "") + "The order's contact won't be changed."
    }
}

struct ContactPicker: View {
    let contacts: [Contact]
    @Binding var chosen: String?
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if search.isEmpty { row(nil, name: "None", details: "The order's contact won't be changed.") }
                ForEach(contacts.filter { $0.matches(search) }) { row($0.id, name: $0.fullName, details: $0.details) }
            }
            .overlay {
                if !contacts.contains(where: { $0.matches(search) }) { ContentUnavailableView.search(text: search) }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Name, email or phone")
            .autocorrectionDisabled()
            .navigationTitle("Contact")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }

    private func row(_ id: String?, name: String, details: String) -> some View {
        Button {
            chosen = id
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(name)
                    Text(details).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                if id == chosen { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
        .accessibilityAddTraits(id == chosen ? .isSelected : [])
    }
}

extension Contact {
    var fullName: String {
        let name = [firstName, lastName].compactMap(\.self).joined(separator: " ")
        return name.isEmpty ? email ?? phone ?? "No name" : name
    }

    /// Tells two contacts with the same name apart.
    var details: String {
        let details = [email, phone].compactMap(\.self).joined(separator: " · ")
        return details.isEmpty ? "No email or phone" : details
    }

    /// Every word typed is somewhere in the name, email or phone.
    func matches(_ search: String) -> Bool {
        let text = [firstName, lastName, email, phone].compactMap(\.self).joined(separator: " ")
        return search.split(separator: " ").allSatisfy { text.localizedStandardContains($0) }
    }
}
