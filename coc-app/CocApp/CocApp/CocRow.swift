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

/// Where a COC stands, as a badge.
struct SendStatusLabel: View {
    let status: SendStatus
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // not a Label: in a list that loses its text at this size
        HStack(spacing: 5) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(text).lineLimit(1).fixedSize()
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(foreground)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(background, in: .capsule)
        .overlay { if isOutlined { Capsule().strokeBorder(Color.brandLime, lineWidth: 1.5) } }
    }

    private var text: String {
        switch status {
        case .inProgress: "In progress"
        case .readyToSend: "Ready to send"
        case .partlySent: "Partly sent"
        case .sent: "Sent"
        case .sentWithConflicts: "Sent, with conflicts"
        }
    }

    private var symbol: String {
        switch status {
        case .inProgress: "pencil"
        case .readyToSend: "paperplane.fill"
        case .partlySent: "exclamationmark.arrow.circlepath"
        case .sent: "checkmark.circle.fill"
        case .sentWithConflicts: "exclamationmark.circle.fill"
        }
    }

    /// Olive can't be seen on a dark background.
    private var isOutlined: Bool { status == .sent && scheme == .dark }

    private var foreground: Color {
        switch status {
        case .inProgress: .primary
        case .readyToSend: .brandOlive
        case .partlySent: .white
        case .sent: scheme == .dark ? .brandLime : .white
        case .sentWithConflicts: .black
        }
    }

    private var background: Color {
        switch status {
        case .inProgress: Color(.secondarySystemFill)
        case .readyToSend: .brandLime
        case .partlySent: Color(red: 0.78, green: 0.11, blue: 0.09)
        case .sent: scheme == .dark ? .clear : .brandOlive
        case .sentWithConflicts: .orange
        }
    }
}
