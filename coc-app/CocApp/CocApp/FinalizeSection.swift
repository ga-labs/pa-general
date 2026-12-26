import CocCore
import SwiftUI

/// The end of the form: finalizing the COC, or when that was done.
struct FinalizeSection: View {
    let editor: CocEditor
    /// What is in the way, found when the button is tapped.
    @State private var problems: [String] = []
    @State private var showsProblems = false
    @State private var isAsking = false
    @State private var showsPDF = false

    private var package: CocPackage { editor.package }

    var body: some View {
        if package.isEditable {
            Section {
                Button("Finalize", systemImage: "checkmark.seal") {
                    problems = package.finalizeProblems.map(package.text)
                    if problems.isEmpty { isAsking = true } else { showsProblems = true }
                }
            } footer: {
                let missing = package.missingSignatures.map(package.label)
                Text(missing.isEmpty ? "All required signatures are there." : "Still to sign: \(missing.formatted()).")
            }
            .alert("Not ready to finalize", isPresented: $showsProblems) {} message: { Text(problems.joined(separator: "\n")) }
            .alert("Finalize this COC?", isPresented: $isAsking) {
                Button("Finalize", action: editor.finalize)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text((package.blankReminder().map { $0 + "\n\n" } ?? "")
                    + "After this, nothing in it can be changed, and no signature can be added or removed.")
            }
        } else if let date = package.state.finalizedAt.flatMap(date(timestamp:)) {
            Section {
                LabeledContent("Finalized", value: date.formatted(date: .abbreviated, time: .shortened))
                // of a changed one it would look like the real record
                if !editor.wasChangedAfterFinalizing {
                    Button("View as PDF", systemImage: "doc.richtext") { showsPDF = true }
                        .fullScreenCover(isPresented: $showsPDF) { PDFSheet(package: package) }
                }
                ExportButton(title: "Export Package", file: ExportedFile(package))
            } footer: {
                Text(exportNote)
            }
        }
    }
}

extension FinalizeSection {
    private var exportNote: String {
        let contents = "The package holds customer data and signatures: only AirDrop it to a lab computer, or save it in Files."
        if editor.wasChangedAfterFinalizing { return "Export it for the admin. Don't send it. " + contents }
        if package.sendStatus.isDone { return contents }
        return "If the iPad can't send this COC, a laptop can, with the package. Afterwards send it here too: that adds the PDF, and nothing is sent twice. "
            + contents
    }
}

extension CocPackage {
    /// Names the fields that are still blank: all of them, or those a role signs for. nil when there are none.
    func blankReminder(for role: SignatureRole? = nil) -> String? {
        let labels = blankFields(for: role).map(\.label), shown = 8
        guard !labels.isEmpty else { return nil }
        let named = labels.count > shown + 1 ? labels.prefix(shown) + ["\(labels.count - shown) more"] : labels[...]
        return "Still blank: \(named.formatted())."
    }

    func text(_ problem: FinalizeProblem) -> String {
        switch problem {
        case .notSigned(let role): "\(label(of: role)) has not signed."
        case .brokenSignature(let key):
            "\(SignatureRole(rawValue: key).map(label) ?? key) has to sign again: something was changed after signing."
        case .unfinishedSamples(let ids): "\(ids.count == 1 ? "1 sample is" : "\(ids.count) samples are") not finished."
        case .cannotBeSent(let reason): "It can't be sent: \(reason)."
        }
    }
}
