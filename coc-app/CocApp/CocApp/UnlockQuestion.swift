import CocCore
import SwiftUI

extension View {
    /// Asks before something that was signed is changed. `roles`: whose signature it is about.
    func asksToUnlock(_ roles: Binding<[SignatureRole]?>, in editor: CocEditor) -> some View {
        alert("This was signed", isPresented: Binding { roles.wrappedValue != nil } set: { if !$0 { roles.wrappedValue = nil } },
              presenting: roles.wrappedValue) { asked in
            Button("Change It", role: .destructive) { editor.unlock(asked) }
            Button("Cancel", role: .cancel) {}
        } message: { asked in
            Text("Signed by \(editor.package.signers(asked).formatted()). If you change it, "
                + (asked.count == 1 ? "that signature is removed and has to be made again." : "those signatures are removed and have to be made again."))
        }
    }
}

extension CocPackage {
    /// Who signed, e.g. "Sam Driver (Sampler)".
    func signers(_ roles: [SignatureRole]) -> [String] {
        roles.compactMap { role in
            state.signatures[role.rawValue].map { "\($0.name) (\(label(of: role)))" }
        }
    }

    func label(of role: SignatureRole) -> String { config?.signatures.first { $0.role == role }?.label ?? role.rawValue }
}

/// The value of a signed field, with a lock. Tapping it asks whether to change it.
struct LockedRow: View {
    let label: String
    let value: String
    let ask: () -> Void

    var body: some View {
        Button(action: ask) {
            LabeledContent(label) {
                HStack {
                    Text(value).multilineTextAlignment(.trailing)
                    Image(systemName: "lock.fill").font(.footnote).accessibilityLabel("Signed")
                }
            }
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
    }
}
