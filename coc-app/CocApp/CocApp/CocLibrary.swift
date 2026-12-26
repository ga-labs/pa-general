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
        var id: String { name }
    }

    /// Newest download first.
    private(set) var packages: [CocPackage] = []
    private(set) var unreadable: [UnreadableFile] = []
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
                return UnreadableFile(name: file.lastPathComponent, reason: isOwn ? "\(error)" : error.localizedDescription)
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

    subscript(packageId: String) -> CocPackage? { packages.first { $0.packageId == packageId } }

    /// The copy to open for an order: the newest.
    func newestCopy(ofOrder orderId: String, location: String?) -> CocPackage? {
        packages.first { $0.document.order.id == orderId && $0.location == location }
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
