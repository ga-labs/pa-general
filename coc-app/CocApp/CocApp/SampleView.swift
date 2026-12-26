import CocCore
import SwiftUI

/// Everything about one sample.
struct SampleView: View {
    @Binding var package: CocPackage
    let config: LocationConfig
    let editor: CocEditor
    @State var id: SampleID
    @State private var asked: [SignatureRole]?
    @FocusState private var typing: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                section(fields.filter { !$0.labOnly })
                section(fields.filter(\.labOnly)).listRowBackground(Color.labOnly)
                Section("Tests") {
                    ForEach(config.assayColumns, id: \.key) { test($0) }
                }
                if package.isEditable && package.canRemove(id) {
                    Button("Remove this sample", role: .destructive) {
                        // perhaps the lab signed for its weight too
                        var without = package
                        without.removeSample(id)
                        if let ask = ask(package.signaturesVoided(by: without)) { return ask() }
                        package = without
                        dismiss()
                    }
                }
            }
            .id(id)  // another sample starts at the top
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(package.title(of: id))
            .navigationBarTitleDisplayMode(.inline)
            .showsSaveProblem(of: editor)
            .asksToUnlock($asked, in: editor)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button("Previous sample", systemImage: "chevron.up") { move(-1) }.disabled(neighbor(-1) == nil)
                    Button("Next sample", systemImage: "chevron.down") { move(1) }.disabled(neighbor(1) == nil)
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    /// A new sample has no use for fields that only QBench fills in.
    private var fields: [FormField] {
        if case .new = id { return config.form.sampleFields.filter { !$0.readonly } }
        return config.form.sampleFields
    }

    @ViewBuilder private func section(_ fields: [FormField]) -> some View {
        if !fields.isEmpty {
            Section {
                ForEach(fields) { field in
                    FieldRow(field: field, options: config.options(field), isEditable: isEditable(field),
                             value: Binding { package.value(field.id, of: id) } set: { package.set(field.id, of: id, to: $0) },
                             typing: $typing, next: { typing = next(after: field) }, problem: package.problems(of: id)[field.id],
                             ask: ask(field.signers()))
                }
            } footer: {
                if fields[0].labOnly { Text("Filled in by the lab, not the client or driver.") }
            }
        }
    }

    @ViewBuilder private func test(_ column: AssayColumn) -> some View {
        let tick = package.tick(column, of: id)
        if tick == .inQBench {
            LabeledContent(column.label, value: "Already in QBench")
        } else {
            Toggle(isOn: Binding { tick.isTicked } set: { isOn in
                if let ask = ask(CocPackage.sampleSigners) { ask() } else { package.setTicked(isOn, column, of: id) }
            }) {
                Text(column.label)
                if case .partly = tick {
                    Text("Has \(package.tests(column, of: id).joined(separator: ", ")) in QBench. Turn on to add the rest.")
                }
            }
            .disabled(!package.isEditable || column.createAssayIds.isEmpty)
        }
    }

    /// Set when this was signed: asks whether to change it.
    private func ask(_ signers: [SignatureRole]) -> (() -> Void)? {
        let locks = editor.locks(signers)
        return locks.isEmpty ? nil : { asked = locks }
    }

    private func isEditable(_ field: FormField) -> Bool { package.isEditable && !field.readonly }

    private func next(after field: FormField) -> String? {
        let typed = (fields.filter { !$0.labOnly } + fields.filter(\.labOnly))
            .filter { $0.type.isTyped && isEditable($0) && editor.locks($0.signers()).isEmpty }
        guard let index = typed.firstIndex(where: { $0.id == field.id }), index + 1 < typed.count else { return nil }
        return typed[index + 1].id
    }

    private func neighbor(_ step: Int) -> SampleID? {
        let ids = package.sampleIDs
        guard let index = ids.firstIndex(of: id), ids.indices.contains(index + step) else { return nil }
        return ids[index + step]
    }

    private func move(_ step: Int) {
        if let other = neighbor(step) { id = other }
    }
}
