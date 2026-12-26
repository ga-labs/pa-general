import CocCore
import Foundation
import Observation

/// The COCs saved on this iPad.
@MainActor @Observable
final class CocLibrary {
    /// A saved file that can't be read. Shown, because it may be the only copy of a signed COC.
    struct UnreadableFile: Equatable, Identifiable {
        let name: String
        let reason: String
        let file: URL
        var id: String { name }
    }

    /// Newest download first.
    private(set) var packages: [CocPackage] = []
    private(set) var unreadable: [UnreadableFile] = []
    /// By package id: why a COC is still in the archive though its time is over, when somebody should look at it.
    private(set) var notDeleted: [String: String] = [:]
    private var isRemovingExpired = false
    /// Why nothing could be loaded.
    private(set) var problem: String?
    private let open: () throws -> PackageStore

    init(open: @escaping () throws -> PackageStore = PackageStore.standard) {
        self.open = open
        load()
    }

    func load() {
        do {
            let contents = try open().contents()
            packages = contents.packages
            unreadable = contents.unreadable.map { file, error in
                // the app's own errors say where in the file; the system's are only readable this way
                let isOwn = error is ModelError || error is JSONError
                return UnreadableFile(name: file.lastPathComponent, reason: isOwn ? "\(error)" : error.localizedDescription, file: file)
            }
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Doesn't read the other files again: this happens after every edit.
    func save(_ package: CocPackage) throws {
        try open().save(package)
        guard problem == nil else { return load() }
        packages.removeAll { $0.packageId == package.packageId }
        packages.append(package)
        packages.sort(by: PackageStore.newerFirst)
    }

    func remove(_ package: CocPackage) throws {
        try open().remove(package.packageId)
        packages.removeAll { $0.packageId == package.packageId }
    }

    // MARK: the archive

    /// Newest in the archive first.
    var archived: [CocPackage] {
        packages.filter(\.isArchived).sorted { ($0.sync.archivedAt ?? "", $0.packageId) > ($1.sync.archivedAt ?? "", $1.packageId) }
    }

    func archive(_ package: CocPackage) throws {
        var package = package
        package.archive()
        try save(package)
    }

    func putBack(_ package: CocPackage) throws {
        var package = package
        package.putBack()
        try save(package)
        notDeleted[package.packageId] = nil
    }

    /// Deletes what was in the archive for 90 days, if its PDF is on the order. Without an answer it stays until the
    /// next time. `isOpen`: on screen right now, so it stays too.
    func removeExpired(at now: Date = Date(), isOpen: (String) -> Bool = { _ in false },
                       isOnOrder: (CocPackage) async throws -> Bool) async {
        guard !isRemovingExpired else { return }
        isRemovingExpired = true
        defer { isRemovingExpired = false }
        for package in packages where package.hasExpired(at: now) {
            let id = package.packageId
            guard !package.wasChangedAfterFinalizing else {
                notDeleted[id] = "Not deleted: it was changed after it was finalized, outside this app. Tell the admin."
                continue
            }
            guard let isThere = try? await isOnOrder(package) else { continue }
            guard isThere else {
                notDeleted[id] = "Not deleted: its PDF is no longer on the order in QBench. Tell the admin."
                continue
            }
            notDeleted[id] = nil
            // the file says whether it was put back in the meantime
            guard !isOpen(id), (try? open().removeExpired(id, at: now)) != nil else { continue }
            packages.removeAll { $0.packageId == id }
        }
    }

    subscript(packageId: String) -> CocPackage? { packages.first { $0.packageId == packageId } }

    /// The copy to open for an order: the newest.
    func newestCopy(ofOrder orderId: String, location: String?) -> CocPackage? {
        packages.first { $0.document.order.id == orderId && $0.location == location }
    }

    /// The copies of an order that were sent, the last one sent first.
    func sentCopies(ofOrder orderId: String, location: String?) -> [CocPackage] {
        packages.filter { $0.document.order.id == orderId && $0.location == location && $0.sendStatus.isDone }
            .sorted { ($0.sync.lastSentAt ?? "") > ($1.sync.lastSentAt ?? "") }
    }

    /// Whether the order was downloaded again after this copy.
    func isOlderCopy(_ package: CocPackage) -> Bool {
        newestCopy(ofOrder: package.document.order.id, location: package.location)?.packageId != package.packageId
    }
}

/// Where a COC stands, for the person holding the iPad.
enum SendStatus: Equatable {
    case inProgress
    case readyToSend
    /// Also when a send was cut off.
    case partlySent
    case sent
    case sentWithConflicts

    init(_ package: CocPackage) {
        self = switch package.sync.status {
        case .notSent: package.state.status == .finalized ? .readyToSend : .inProgress
        case .sending, .partial: .partlySent
        case .sent: .sent
        case .sentWithConflicts: .sentWithConflicts
        }
    }

    /// Everything that can be sent is in QBench.
    var isDone: Bool { self == .sent || self == .sentWithConflicts }
}

extension CocPackage {
    var title: String { document.order.displayId ?? document.order.id }

    var customerName: String { document.order.customer.name.isEmpty ? "No customer" : document.order.customer.name }

    var sendStatus: SendStatus { SendStatus(self) }

    var downloadedAt: Date? { date(timestamp: createdAt) }

    var sentAt: Date? { sync.lastSentAt.flatMap(date(timestamp:)) }
}
