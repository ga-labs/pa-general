import Foundation

/// The archive: finished COCs, out of the way but still on the iPad. After 90 days they may be deleted, because
/// the PDF on the order in QBench is then the record.
extension CocPackage {
    public static let archiveDays = 90

    /// Whether everything is in QBench, the PDF too.
    public var isComplete: Bool {
        (sync.status == .sent || sync.status == .sentWithConflicts) && sync.pdf?.attachedAt != nil
    }

    public var isArchived: Bool { sync.archivedAt != nil }

    /// Does nothing when it isn't complete, or archived already.
    public mutating func archive(at date: Date = Date()) {
        if isComplete && !isArchived { sync.archivedAt = timestamp(date) }
    }

    /// Out of the archive. Archived again, its 90 days start over.
    public mutating func putBack() { sync.archivedAt = nil }

    /// Until when it stays in the archive at least.
    public var archivedUntil: Date? {
        sync.archivedAt.flatMap(date(timestamp:))?.addingTimeInterval(Double(Self.archiveDays) * 86_400)
    }

    public func hasExpired(at now: Date = Date()) -> Bool {
        isComplete && archivedUntil.map { $0 <= now } ?? false
    }
}

extension PackageStore {
    /// Deletes a COC whose time in the archive is over. Only after its PDF was seen on the order just now: this
    /// iPad's clock may be wrong. Goes by what is in the file, not by what is on screen.
    public func removeExpired(_ packageId: String, at now: Date = Date()) throws {
        let package = try load(packageId)
        guard package.hasExpired(at: now) else {
            throw ModelError(path: "package", message: "its time in the archive is not over, so it can't be deleted")
        }
        guard !package.wasChangedAfterFinalizing else {
            throw ModelError(path: "package", message: "it was changed after it was finalized, so it can't be deleted")
        }
        try delete(packageId)
    }
}
