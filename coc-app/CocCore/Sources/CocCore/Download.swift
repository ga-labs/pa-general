import Foundation

public enum DownloadError: Error, Equatable, LocalizedError {
    /// The location's config needs a newer app.
    case appTooOld(needed: String, installed: String)
    /// The relay sent something for another location or order.
    case mismatch(String)

    public var errorDescription: String? {
        switch self {
        case .appTooOld(let needed, let installed):
            "This app (version \(installed)) is too old for this location. Update it to version \(needed) or later."
        case .mismatch(let message): message
        }
    }
}

extension RelayClient {
    /// An order as a new package, with the config as it is now. Not saved yet: the user first confirms that it
    /// is the right order. Fails as a whole if any part can't be fetched.
    public func download(orderId: String, appVersion: String) async throws -> (package: CocPackage, warnings: [String]) {
        let configJSON = try await getConfig()
        // first, because a config for a newer app may hold things this one can't read
        guard let needed = configJSON["min_app_version"]?.string, let neededParts = Self.versionParts(needed) else {
            throw ModelError(path: "config.min_app_version", message: "missing or not a version number")
        }
        guard let installed = Self.versionParts(appVersion), !installed.lexicographicallyPrecedes(neededParts) else {
            throw DownloadError.appTooOld(needed: needed, installed: appVersion)
        }
        let config = try LocationConfig(json: configJSON)
        guard config.location == location else {
            throw DownloadError.mismatch("The config for \(location) is for \(config.location). Ask the admin.")
        }

        let order = try await getOrder(orderId)
        guard order["id"]?.text == orderId else {
            throw DownloadError.mismatch("QBench sent order \(order["id"]?.text ?? "without a number") instead of \(orderId).")
        }
        var customer: JSONValue?
        var contacts: [JSONValue] = []
        if let customerId = order["customer_account_id"], customerId.isTruthy {
            async let fetchedCustomer = getCustomer(customerId.pythonText)
            async let fetchedContacts = getContacts(customerId.pythonText)
            (customer, contacts) = try await (fetchedCustomer, fetchedContacts)
        }
        let (document, warnings) = try DocumentBuilder.build(order: order, customer: customer, contacts: contacts, config: config)
        return (CocPackage(document: document, config: config), warnings)
    }

    /// The same for an order as it was typed, refusing one with another display id.
    public func download(_ typed: OrderReference, appVersion: String) async throws -> (package: CocPackage, warnings: [String]) {
        let result = try await download(orderId: typed.id, appVersion: appVersion)
        try typed.check(result.package.document.order)
        return result
    }

    /// "1.10.0" as [1, 10], so that versions compare number by number and 1.0 equals 1. nil: not a version.
    private static func versionParts(_ version: String) -> [Int]? {
        let pieces = version.split(separator: ".", omittingEmptySubsequences: false)
        var parts = pieces.compactMap { piece in piece.utf8.allSatisfy { (0x30...0x39).contains($0) } ? Int(piece) : nil }
        guard parts.count == pieces.count else { return nil }
        while parts.last == 0 { parts.removeLast() }
        return parts
    }
}
