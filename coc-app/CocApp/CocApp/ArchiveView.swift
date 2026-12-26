import CocCore
import SwiftUI

/// The archived COCs on this iPad. Tapping one opens it, swiping puts it back.
struct ArchiveView: View {
    let library: CocLibrary
    let putBack: (CocPackage) -> Void

    var body: some View {
        List {
            Section {
                ForEach(library.archived, id: \.packageId) { package in
                    NavigationLink(value: Screen.coc(package.packageId)) {
                        let why = library.notDeleted[package.packageId]
                        VStack(alignment: .leading, spacing: 4) {
                            CocRow(package: package, isOlderCopy: false, showsArchiveNote: why == nil)
                            if let why {
                                Label(why, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.orange)
                            }
                        }
                    }
                    .swipeActions(allowsFullSwipe: false) {
                        Button("Put Back", systemImage: "arrow.uturn.backward") { putBack(package) }.tint(.brandOlive)
                    }
                }
            } footer: {
                if !library.archived.isEmpty {
                    Text("Archived COCs are deleted from this iPad after \(CocPackage.archiveDays) days, once their PDF is confirmed on the order in QBench. Swipe to put one back.")
                }
            }
        }
        .overlay {
            if library.archived.isEmpty { ContentUnavailableView("Nothing archived", systemImage: "archivebox") }
        }
        .navigationTitle("Archived")
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension CocPackage {
    /// How long it stays in the archive, for the person holding the iPad.
    var archiveNote: String? {
        guard isArchived, let until = archivedUntil else { return nil }
        return hasExpired() ? "Will be deleted once its PDF is confirmed in QBench"
            : "On this iPad until \(until.formatted(date: .abbreviated, time: .omitted))"
    }
}
