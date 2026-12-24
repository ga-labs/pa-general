import CocCore
import SwiftUI

/// One COC: the form, drawn from the config it was downloaded with.
struct CocView: View {
    @State var package: CocPackage
    @FocusState private var typing: String?

    var body: some View {
        Form {
            OrderSummary(package: package)
            Section { SendStatusLabel(status: package.sendStatus) }
            if let config = package.config {
                ForEach(config.form.sections) { section in
                    Section {
                        ForEach(section.fields) { row($0, config) }
                    } header: {
                        Text(section.label)
                    } footer: {
                        if section.labOnly { Text("Filled in by the lab, not the client or driver.") }
                    }
                    .listRowBackground(section.labOnly ? Color.labOnly : nil)
                }
            } else {
                Text("This COC was saved without its form.")
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(package.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func row(_ field: FormField, _ config: LocationConfig) -> some View {
        if field.type == .contact {
            LabeledContent(field.label, value: package.chosenContact?.fullName ?? "None")
        } else {
            FieldRow(field: field, options: config.options(field), isEditable: isEditable(field),
                     value: Binding { package.value(field) } set: { package.set(field, to: $0) },
                     typing: $typing) { typing = next(after: field, config) }
        }
    }

    /// A finalized COC is only shown: it is what was signed, and what is sent.
    private func isEditable(_ field: FormField) -> Bool { package.state.status == .draft && !field.readonly }

    /// The next field that takes the keyboard, or nil to put it away.
    private func next(after field: FormField, _ config: LocationConfig) -> String? {
        let typed = config.form.sections.flatMap(\.fields).filter { $0.type.isTyped && isEditable($0) }
        guard let index = typed.firstIndex(where: { $0.id == field.id }), index + 1 < typed.count else { return nil }
        return typed[index + 1].id
    }
}

extension Color {
    /// Behind what only the lab fills in.
    static let labOnly = Color.yellow.opacity(0.15)
}

extension Contact {
    var fullName: String {
        let name = [firstName, lastName].compactMap(\.self).joined(separator: " ")
        return name.isEmpty ? email ?? phone ?? "No name" : name
    }
}
