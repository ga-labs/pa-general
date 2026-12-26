import CocCore
import SwiftUI

/// One COC in the list.
struct CocRow: View {
    let package: CocPackage
    let isOlderCopy: Bool
    /// Not when the row says why it wasn't deleted.
    var showsArchiveNote = true

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(package.title).font(.headline)
                Text(package.customerName)
                Text(details).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            SendStatusLabel(status: package.sendStatus)
        }
        .padding(.vertical, 4)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .accessibilityElement(children: .combine)
    }

    private var details: String {
        var parts = [package.location?.uppercased(), package.sampleIDs.sampleCount]
        if package.sendStatus.isDone, let date = package.sentAt {
            parts.append("Sent \(date.formatted(date: .abbreviated, time: .shortened))")
        } else if let date = package.downloadedAt {
            parts.append("Downloaded \(date.formatted(date: .abbreviated, time: .shortened))")
        }
        if showsArchiveNote { parts.append(package.archiveNote) }
        if isOlderCopy { parts.append("Older copy") }
        return parts.compactMap(\.self).joined(separator: " · ")
    }
}

struct SendStatusLabel: View {
    let status: SendStatus

    var body: some View {
        Label(text, systemImage: symbol).foregroundStyle(color).font(.callout)
    }

    private var text: String {
        switch status {
        case .inProgress: "In progress"
        case .readyToSend: "Ready to send"
        case .partlySent: "Partly sent. Send again to finish"
        case .sent: "Sent"
        case .sentWithConflicts: "Sent, with conflicts"
        }
    }

    private var symbol: String {
        switch status {
        case .inProgress: "pencil"
        case .readyToSend: "paperplane"
        case .partlySent: "exclamationmark.arrow.circlepath"
        case .sent: "checkmark.circle.fill"
        case .sentWithConflicts: "exclamationmark.circle"
        }
    }

    private var color: Color {
        switch status {
        case .inProgress: .secondary
        case .readyToSend: .blue
        case .partlySent: .red
        case .sent: .green
        case .sentWithConflicts: .orange
        }
    }
}
