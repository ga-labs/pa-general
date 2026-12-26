import CocCore
import PencilKit
import SwiftUI

/// Signing with a finger or an Apple Pencil.
struct SignView: View {
    let signature: FormSignature
    let config: LocationConfig
    let editor: CocEditor
    @State private var name: String
    @State private var drawing = PKDrawing()
    @Environment(\.dismiss) private var dismiss

    init(signature: FormSignature, config: LocationConfig, editor: CocEditor) {
        self.signature = signature
        self.config = config
        self.editor = editor
        _name = State(initialValue: config.nameField(of: signature.role).flatMap(editor.package.value) ?? "")
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(statements, id: \.self) { Text($0).font(.callout) }
                Text("You are signing for: \(config.covered(by: signature.role).formatted()).")
                    .font(.callout).foregroundStyle(.secondary)
                if let blank = editor.package.blankReminder(for: signature.role) {
                    Label { Text(blank) } icon: { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange) }
                        .font(.callout)
                }
                if unfinished > 0 {
                    Label("\(unfinished == 1 ? "1 sample is" : "\(unfinished) samples are") not finished yet.",
                          systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                }
                LabeledContent("Printed Name") {
                    TextField("Required", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                }
                SignaturePad(drawing: $drawing)
                    .frame(minHeight: 160, maxHeight: 280)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay { RoundedRectangle(cornerRadius: 10).stroke(.secondary) }
                    .overlay(alignment: .bottom) {
                        if drawing.strokes.isEmpty {
                            Text("Sign here").foregroundStyle(.gray).padding().allowsHitTesting(false)
                        }
                    }
                Button("Clear", systemImage: "arrow.counterclockwise") { drawing = PKDrawing() }
                    .disabled(drawing.strokes.isEmpty)
                Spacer(minLength: 0)
            }
            .padding()
            .navigationTitle("\(signature.label) Signature")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sign") {
                        guard let png = drawing.signaturePNG else { return }
                        editor.sign(signature.role, name: name, imagePNG: png)
                        dismiss()
                    }
                    .disabled(name.allSatisfy(\.isWhitespace) || !drawing.isSignature)
                }
            }
        }
        .interactiveDismissDisabled()  // a stroke downward isn't a swipe
    }

    /// What the signer agrees to.
    private var statements: [String] {
        [signature.role == .client ? editor.package.document.lab.termsText : nil, signature.statement].compactMap(\.self)
    }

    private var unfinished: Int {
        guard signature.role == .client else { return 0 }
        return editor.package.sampleIDs.filter { !editor.package.problems(of: $0).isEmpty }.count
    }
}

private struct SignaturePad: UIViewRepresentable {
    @Binding var drawing: PKDrawing

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.drawingPolicy = .anyInput
        canvas.tool = PKInkingTool(.pen, color: .black, width: 4)
        canvas.overrideUserInterfaceStyle = .light  // else black ink is white in Dark Mode
        canvas.backgroundColor = .white
        canvas.isScrollEnabled = false
        canvas.delegate = context.coordinator
        canvas.isAccessibilityElement = true
        canvas.accessibilityLabel = "Signature"
        canvas.accessibilityTraits = .allowsDirectInteraction
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        context.coordinator.drawing = $drawing
        if canvas.drawing != drawing { canvas.drawing = drawing }
    }

    func makeCoordinator() -> Coordinator { Coordinator(drawing: $drawing) }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var drawing: Binding<PKDrawing>

        init(drawing: Binding<PKDrawing>) { self.drawing = drawing }

        func canvasViewDrawingDidChange(_ canvas: PKCanvasView) { drawing.wrappedValue = canvas.drawing }
    }
}

extension PKDrawing {
    /// More than a touch by accident.
    var isSignature: Bool { max(bounds.width, bounds.height) > 30 }

    /// data:image/png;base64,... of just the signature, black on white.
    var signaturePNG: String? {
        guard !strokes.isEmpty else { return nil }
        let area = bounds.insetBy(dx: -8, dy: -8)
        var ink = UIImage()
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent { ink = image(from: area, scale: 2) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let png = UIGraphicsImageRenderer(size: area.size, format: format).pngData { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: area.size))
            ink.draw(at: .zero)
        }
        return "data:image/png;base64," + png.base64EncodedString()
    }
}

extension LocationConfig {
    /// What a signature covers, for the signer.
    func covered(by role: SignatureRole) -> [String] {
        var parts = form.sections.filter { section in section.fields.contains { $0.signers(in: section).contains(role) } }.map { section in
            // open until the end, so nobody signs for these
            let open = section.fields.filter { $0.signers(in: section).isEmpty }.map(\.label)
            return section.label + (open.isEmpty ? "" : " (except \(open.formatted()))")
        }
        if role == .client {
            parts.append("the samples and their tests")
        } else if form.sampleFields.contains(where: { $0.signers().contains(role) }) {
            parts.append("the lab's details of the samples")
        }
        return parts
    }
}
