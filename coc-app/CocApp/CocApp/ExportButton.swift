import CocCore
import CoreTransferable
import SwiftUI

/// A saved COC as a file, to bring to a laptop with AirDrop or Files.
struct ExportedFile: Transferable {
    let name: String
    /// When it is shared, not before.
    let read: @Sendable () throws -> Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { try $0.read() }.suggestedFileName { $0.name }
    }
}

extension ExportedFile {
    /// What coc_push.py reads: the same as the file on this iPad.
    init(_ package: CocPackage) {
        self.init(name: package.exportName) { package.json.data(pretty: true) }
    }
}

struct ExportButton: View {
    let title: String
    let file: ExportedFile

    var body: some View {
        ShareLink(item: file, preview: SharePreview(file.name)) {
            Label(title, systemImage: "square.and.arrow.up")
        }
    }
}
