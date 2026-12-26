import CocCore
import SwiftUI

/// One signature on the form: who signed and when, or the way to sign.
struct SignatureRow: View {
    let signature: FormSignature
    let config: LocationConfig
    let editor: CocEditor
    @State private var opened: Opened?

    /// What was tapped. Kept while the sheet closes, when the signature has just been made or removed.
    private enum Opened: Identifiable {
        case sign, signed(Signature)

        var id: Bool { if case .sign = self { true } else { false } }
    }

    private var signed: Signature? { editor.package.state.signatures[signature.role.rawValue] }

    var body: some View {
        Button { opened = signed.map(Opened.signed) ?? .sign } label: {
            LabeledContent("\(signature.label) Signature") {
                if let signed {
                    HStack(spacing: 12) {
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(signed.name)
                            Text(signed.localTime).font(.footnote).foregroundStyle(.secondary)
                        }
                        SignatureImage(signature: signed).frame(width: 120, height: 48)
                    }
                } else if editor.package.isEditable {
                    // not a Label: in a form row that takes the height of two
                    HStack {
                        Image(systemName: "signature").accessibilityHidden(true)
                        Text("Sign")
                    }
                    .foregroundStyle(.tint)
                } else {
                    Text("Not signed")
                }
            }
            .contentShape(Rectangle())
        }
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .foregroundStyle(.primary)
        .disabled(signed == nil && !editor.package.isEditable)
        .sheet(item: $opened) { opened in
            switch opened {
            case .sign: SignView(signature: signature, config: config, editor: editor)
            case .signed(let signed): SignedView(signature: signature, signed: signed, editor: editor)
            }
        }
    }
}

/// On white, as on paper, also in Dark Mode.
struct SignatureImage: View {
    let signature: Signature

    var body: some View {
        Group {
            if let image = signature.image {
                Image(uiImage: image).resizable().scaledToFit().padding(4)
            } else {
                Image(systemName: "questionmark").foregroundStyle(.black)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.white, in: RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
    }
}

/// A signature that was made, and taking it off.
private struct SignedView: View {
    let signature: FormSignature
    let signed: Signature
    let editor: CocEditor
    @State private var isAsking = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SignatureImage(signature: signed).frame(height: 180)
                    LabeledContent("Name", value: signed.name)
                    LabeledContent("Signed", value: signed.localTime)
                }
                if editor.package.isEditable {
                    Button("Remove this signature", role: .destructive) { isAsking = true }
                }
            }
            .navigationTitle("\(signature.label) Signature")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .alert("Remove this signature?", isPresented: $isAsking) {
                Button("Remove", role: .destructive) {
                    dismiss()
                    editor.removeSignature(signature.role)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("\(signed.name) has to sign again.")
            }
        }
    }
}

extension Signature {
    var image: UIImage? {
        guard let comma = imagePNG.firstIndex(of: ","), let data = Data(base64Encoded: String(imagePNG[imagePNG.index(after: comma)...]))
        else { return nil }
        return UIImage(data: data)
    }

    /// When it was signed, by the clock where that was.
    var localTime: String {
        guard let date = date(timestamp: signedAt) else { return signedAt }
        let zone = tzOffsetMin.flatMap { TimeZone(secondsFromGMT: -$0 * 60) } ?? .current
        return date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: zone))
    }
}
