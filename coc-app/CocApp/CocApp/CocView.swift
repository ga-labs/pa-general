import CocCore
import SwiftUI

/// One COC: the form, drawn from the config it was downloaded with.
struct CocView: View {
    @State private var editor: CocEditor
    @State private var showsSamples = false
    @State private var sending: SendModel?
    @State private var asksToArchive = false
    /// Whose signed fields somebody wants to change.
    @State private var asked: [SignatureRole]?
    @FocusState private var typing: String?
    @Environment(\.dismiss) private var dismiss

    private let send: SendModel.Send

    init(_ package: CocPackage, write: @escaping (CocPackage) throws -> Void, send: @escaping SendModel.Send) {
        _editor = State(initialValue: CocEditor(package, write: write))
        self.send = send
    }

    private var package: CocPackage { editor.package }

    private var edited: Binding<CocPackage> { Binding { editor.package } set: { editor.update($0) } }

    var body: some View {
        Form {
            CocHeader(package: package, isChanged: editor.wasChangedAfterFinalizing)
                .listRowInsets(EdgeInsets())
            sendSection
            SentLines(package: package)
            if let config = package.config {
                Section {
                    Button { showsSamples = true } label: {
                        HStack {
                            LabeledContent("Samples and tests", value: samples)
                            Image(systemName: "chevron.forward").font(.footnote.bold()).foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .foregroundStyle(.primary)
                }
                ForEach(config.form.sections) { section in
                    Section {
                        ForEach(section.fields) { row($0, in: section, config) }
                        signatures(config.signatures(in: section), config)
                    } header: {
                        Text(section.label)
                    } footer: {
                        if section.labOnly { Text("Filled in by the lab, not the client or driver.") }
                    }
                    .listRowBackground(section.labOnly ? Color.labOnly : nil)
                }
                let others = config.signatures(in: nil)
                if !others.isEmpty { Section("Signatures") { signatures(others, config) } }
                FinalizeSection(editor: editor)
            } else {
                Text("This COC was saved without its form.")
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(package.title)
        .navigationBarTitleDisplayMode(.inline)
        .showsSaveProblem(of: editor)
        .asksToUnlock($asked, in: editor)
        .onAppear(perform: editor.open)
        // asked after the result was read, and only when everything arrived
        .sheet(item: $sending, onDismiss: { asksToArchive = package.isComplete && !package.isArchived }) { SendView(model: $0) }
        .alert("Archive this order?", isPresented: $asksToArchive) {
            Button("Archive", action: archive)
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("Everything is in QBench, and the PDF is on the order. In the archive this COC can be opened or put back for \(CocPackage.archiveDays) days. After that it is deleted from this iPad.")
        }
        .navigationDestination(isPresented: $showsSamples) {
            if let config = package.config { SamplesView(package: edited, config: config, editor: editor) }
        }
    }

    /// Nothing while it is being filled in.
    @ViewBuilder private var sendSection: some View {
        if editor.wasChangedAfterFinalizing {
            Section {
                Label("This COC was changed after it was finalized, outside this app. Don't send it, and tell the admin.",
                      systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
        }
        if package.sendStatus.isDone, let date = package.sentAt {
            Section {
                LabeledContent("Sent", value: date.formatted(date: .abbreviated, time: .shortened))
                if package.isArchived {
                    LabeledContent("Archived", value: package.archiveNote ?? "")
                    Button("Put Back", systemImage: "arrow.uturn.backward", action: editor.putBack)
                } else if package.isComplete {
                    Button("Archive", systemImage: "archivebox", action: archive)
                }
            }
        } else if !package.isEditable && !editor.wasChangedAfterFinalizing {
            Section {
                Button(package.sendStatus == .partlySent ? "Send Again" : "Send to QBench", systemImage: "paperplane.fill") {
                    sending = SendModel(package, send: send, sent: editor.adopt)
                }
                .mainButtonRow()
                .disabled(editor.problem != nil)
            }
        }
    }

    /// Back to the list, unless it couldn't be saved.
    private func archive() {
        editor.archive()
        if editor.problem == nil { dismiss() }
    }

    private var samples: String {
        let ids = package.sampleIDs, unfinished = ids.filter { !package.problems(of: $0).isEmpty }.count
        return ids.sampleCount + (unfinished == 0 ? "" : ", \(unfinished) to finish")
    }

    private func signatures(_ signatures: [FormSignature], _ config: LocationConfig) -> some View {
        ForEach(signatures) { SignatureRow(signature: $0, config: config, editor: editor) }
    }

    @ViewBuilder private func row(_ field: FormField, in section: FormSection, _ config: LocationConfig) -> some View {
        let locks = editor.locks(field.signers(in: section)), ask = locks.isEmpty ? nil : { asked = locks }
        if field.type == .contact {
            ContactRow(label: field.label, isEditable: isEditable(field), package: edited, ask: ask)
        } else {
            FieldRow(field: field, options: config.options(field), isEditable: isEditable(field),
                     value: Binding { package.value(field) } set: { edited.wrappedValue.set(field, to: $0) },
                     typing: $typing, next: { typing = next(after: field, config) }, ask: ask)
        }
    }

    private func isEditable(_ field: FormField) -> Bool { package.isEditable && !field.readonly }

    /// The next field that takes the keyboard, or nil to put it away.
    private func next(after field: FormField, _ config: LocationConfig) -> String? {
        let typed = config.form.sections.flatMap { section in
            section.fields.filter { $0.type.isTyped && isEditable($0) && editor.locks($0.signers(in: section)).isEmpty }
        }
        guard let index = typed.firstIndex(where: { $0.id == field.id }), index + 1 < typed.count else { return nil }
        return typed[index + 1].id
    }
}

extension CocPackage {
    /// A finalized COC is only shown: it is what was signed, and what is sent.
    var isEditable: Bool { state.status == .draft }
}

extension Collection {
    var sampleCount: String { count == 1 ? "1 sample" : "\(count) samples" }
}

extension Color {
    /// Behind what only the lab fills in.
    static let labOnly = Color.yellow.opacity(0.15)
}
