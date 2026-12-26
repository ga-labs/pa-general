import CocCore
import PDFKit
import SwiftUI

/// The COC as the PDF that goes to QBench.
struct PDFSheet: View {
    @State private var pdf: PDFDocument?
    @Environment(\.dismiss) private var dismiss

    init(package: CocPackage) { _pdf = State(initialValue: package.pdf.flatMap(PDFDocument.init(data:))) }

    var body: some View {
        NavigationStack {
            Group {
                if let pdf {
                    PDFPages(pdf: pdf).ignoresSafeArea(edges: .bottom)
                } else {
                    ContentUnavailableView("The PDF can't be made", systemImage: "doc.questionmark")
                }
            }
            .navigationTitle("PDF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

private struct PDFPages: UIViewRepresentable {
    let pdf: PDFDocument

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.document = pdf
        view.autoScales = true
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {}
}
