import Foundation

/// The COCs saved on this iPad, one file per download: coc-<package id>.json. Downloading an order again
/// makes another file, so a copy that was filled in or signed is never overwritten by a blank one.
///
/// The files have the same format as coc_push.py's (`save_package`), so a laptop can send them too.
public struct PackageStore: Sendable {
    public let folder: URL

    public init(folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        removeLeftovers()
    }

    /// In the app's Application Support folder, which only the app itself uses.
    public static func standard() throws -> PackageStore {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        return try PackageStore(folder: support.appendingPathComponent("COCs", isDirectory: true))
    }

    /// Replaces the package's file in one step: if the app is killed or the save fails, the previous version
    /// is still there, whole. On an iPad the file can only be read and written while it is unlocked.
    public func save(_ package: CocPackage) throws {
        #if os(iOS)
        let options: Data.WritingOptions = .completeFileProtection
        #else
        let options: Data.WritingOptions = []
        #endif
        let target = try file(package.packageId)
        let temporary = folder.appendingPathComponent(Self.temporaryPrefix + UUID().uuidString)
        do {
            try package.json.data(pretty: true).write(to: temporary, options: options)
            let handle = try FileHandle(forWritingTo: temporary)
            defer { try? handle.close() }
            try handle.synchronize()  // on disk before it takes the old one's place
            guard rename(temporary.path, target.path) == 0 else {
                throw CocoaError(.fileWriteUnknown, userInfo: [
                    NSFilePathErrorKey: target.path,
                    NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(errno)),
                ])
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    /// Half-written files from saves that were cut off: they hold customer data. A minute old, so not one
    /// that is being written right now.
    private func removeLeftovers() {
        let manager = FileManager.default
        for name in (try? manager.contentsOfDirectory(atPath: folder.path)) ?? []
        where name.hasPrefix(Self.temporaryPrefix) {
            let file = folder.appendingPathComponent(name)
            let modified = (try? manager.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
            if let modified, modified < Date(timeIntervalSinceNow: -60) { try? manager.removeItem(at: file) }
        }
    }

    public func load(_ packageId: String) throws -> CocPackage {
        try CocPackage(data: Data(contentsOf: file(packageId)))
    }

    /// Deletes a copy that nobody needs anymore (`canRemove`). Goes by what is in the file, not by what is on screen.
    public func remove(_ packageId: String) throws {
        guard try load(packageId).canRemove else {
            throw ModelError(path: "package", message: "it was signed or sent, so it can't be deleted")
        }
        try delete(packageId)
    }

    /// For `remove` and `removeExpired`, which check first.
    func delete(_ packageId: String) throws { try FileManager.default.removeItem(at: file(packageId)) }

    public struct Contents: Sendable {
        /// Newest download first.
        public var packages: [CocPackage] = []
        /// Files that can't be read, to show rather than hide: one may be the only copy of a signed COC.
        public var unreadable: [(file: URL, error: any Error)] = []
    }

    public func contents() throws -> Contents {
        var contents = Contents()
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        where name.hasPrefix(Self.prefix) && name.hasSuffix(Self.suffix) {
            let file = folder.appendingPathComponent(name)
            do {
                contents.packages.append(try CocPackage(data: Data(contentsOf: file)))
            } catch {
                contents.unreadable.append((file, error))
            }
        }
        contents.packages.sort(by: Self.newerFirst)
        return contents
    }

    /// The order of `contents().packages`.
    public static func newerFirst(_ a: CocPackage, _ b: CocPackage) -> Bool {
        (a.createdAt, a.packageId) > (b.createdAt, b.packageId)
    }

    /// The copies of one order, newest first. Order numbers are only unique within a location.
    public func copies(ofOrder orderId: String, location: String) throws -> [CocPackage] {
        try contents().packages.filter { $0.document.order.id == orderId && $0.location == location }
    }

    private static let prefix = "coc-", suffix = ".json", temporaryPrefix = ".saving-"

    /// The id becomes a file name, so one from a file that isn't ours must not lead outside the folder.
    private func file(_ packageId: String) throws -> URL {
        let allowed = packageId.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"): true
            default: false
            }
        }
        guard allowed, !packageId.isEmpty else {
            throw ModelError(path: "package.package_id", message: "\"\(packageId)\" can't be used as a file name")
        }
        return folder.appendingPathComponent(Self.prefix + packageId + Self.suffix)
    }
}

extension CocPackage {
    /// Whether this copy may be deleted: not signed, and nothing of it was sent.
    public var canRemove: Bool {
        state.status == .draft && state.signatures.isEmpty && sync.status == .notSent
    }

    /// Whether anything was filled in, as opposed to only looked at.
    public var wasEdited: Bool { state.audit.contains { $0.action != .opened } }
}
