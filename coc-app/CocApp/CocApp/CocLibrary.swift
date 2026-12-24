import CocCore
import Foundation
import Observation

/// The COCs saved on this iPad.
@MainActor @Observable
final class CocLibrary {
    /// Newest download first.
    private(set) var packages: [CocPackage] = []
    private(set) var problem: String?
    private let open: () throws -> PackageStore

    init(open: @escaping () throws -> PackageStore = PackageStore.standard) {
        self.open = open
        load()
    }

    func load() {
        do {
            packages = try open().contents().packages
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    func save(_ package: CocPackage) throws {
        try open().save(package)
        load()
    }

    subscript(packageId: String) -> CocPackage? { packages.first { $0.packageId == packageId } }

    /// The copy to open for an order: the newest.
    func newestCopy(ofOrder orderId: String, location: String) -> CocPackage? {
        packages.first { $0.document.order.id == orderId && $0.location == location }
    }
}

extension CocPackage {
    var title: String { document.order.displayId ?? document.order.id }

    var customerName: String { document.order.customer.name.isEmpty ? "No customer" : document.order.customer.name }

    /// Not, or not completely, in QBench yet.
    var isUnsent: Bool { sync.status != .sent && sync.status != .sentWithConflicts }
}
