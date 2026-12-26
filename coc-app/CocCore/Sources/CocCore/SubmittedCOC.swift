import Foundation

/// A COC that was already sent for an order, by this iPad or another one. Known by the PDF on the order, which Send
/// attaches when everything else has arrived.
public struct SubmittedCOC: Equatable, Sendable {
    public let fileName: String
    /// When it was finalized, by the clock where it was signed. The zone isn't in the name: show it in GMT.
    public let completedAt: Date

    /// nil when it isn't a name that `CocPackage.pdfName` gives: some other attachment.
    public init?(fileName: String) {
        guard let match = fileName.wholeMatch(of: /COC .+ (\d{4}-\d{2}-\d{2} \d{6})\.pdf/) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt
        formatter.dateFormat = "yyyy-MM-dd HHmmss"
        guard let date = formatter.date(from: String(match.1)) else { return nil }
        self.fileName = fileName
        completedAt = date
    }
}

extension RelayClient {
    /// The COCs that were sent for an order, newest first. One sent with coc_push.py isn't among them: it has no PDF.
    public func submittedCOCs(ofOrder id: String) async throws -> [SubmittedCOC] {
        Set(try await attachmentTexts(ofOrder: id)).compactMap(SubmittedCOC.init)
            .sorted { ($0.completedAt, $0.fileName) > ($1.completedAt, $1.fileName) }
    }
}
