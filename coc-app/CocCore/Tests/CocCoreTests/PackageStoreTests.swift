import XCTest
@testable import CocCore

final class PackageStoreTests: XCTestCase {
    var folder: URL!
    var store: PackageStore!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("coc-store-\(UUID().uuidString)")
        store = try PackageStore(folder: folder)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    func files() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }

    func testSaveEditSaveLoad() throws {
        var package = try Golden.package("ny-newer-app")
        try store.save(package)
        package.state.fields.set("email_to", to: "new@example.com")
        try store.save(package)
        XCTAssertEqual(try store.load(package.packageId), package)
        XCTAssertEqual(try files(), ["coc-\(package.packageId).json"], "one file, nothing left behind")
        // a new store on the same folder, as after a restart
        XCTAssertEqual(try PackageStore(folder: folder).contents().packages, [package])
    }

    /// coc_push.py on a laptop must be able to use the file: byte for byte what its save_package writes.
    func testSameFileAsPython() throws {
        let package = try Golden.package("ma-filled")
        try store.save(package)
        let saved = try Data(contentsOf: folder.appendingPathComponent("coc-\(package.packageId).json"))
        XCTAssertEqual(saved + Data("\n".utf8), try Golden.data("push/ma-filled/package.json"))
    }

    func testDownloadingAgainKeepsTheFilledInCopy() throws {
        let filled = try Golden.package("ma-filled")
        try store.save(filled)
        let fresh = CocPackage(document: filled.document, config: filled.config, createdAt: "2026-12-25T08:00:00+00:00")
        try store.save(fresh)
        let otherOrder = try Golden.package("ny-filled")
        try store.save(otherOrder)

        XCTAssertEqual(try store.copies(ofOrder: "4242", location: "ma"), [fresh, filled], "newest first")
        XCTAssertEqual(try store.copies(ofOrder: "35", location: "ny-sandbox"), [otherOrder])
        XCTAssertEqual(try store.copies(ofOrder: "35", location: "ma"), [], "same number, other location")
        XCTAssertEqual(try Golden.package("ma-nothing-edited").location, "ma", "without a config: from the document")
    }

    func testOnlyUnsignedCopiesThatWereNeverSentCanBeRemoved() throws {
        let filled = try Golden.package("ma-filled")
        let signature = Signature(name: "Pat Example", imagePNG: "data:image/png;base64,", signedAt: "2026-12-24T12:00:00Z",
                                  tzOffsetMin: 300, sectionHash: "0")
        var draft = CocPackage(document: filled.document, config: filled.config)
        XCTAssertFalse(draft.wasEdited)
        draft.state.audit.append(AuditEntry(.opened))
        XCTAssertFalse(draft.wasEdited, "only looked at")
        draft.state.audit.append(AuditEntry(.fieldChanged))
        XCTAssert(draft.wasEdited)

        var signed = draft, finalized = draft
        signed.state.signatures["client"] = signature
        finalized.state.status = .finalized
        let sent = [Sync.Status.sending, .partial, .sent, .sentWithConflicts].map { status in
            var package = draft
            package.sync.status = status
            return package
        }
        for package in [signed, finalized] + sent {
            try store.save(package)
            XCTAssertThrowsError(try store.remove(package.packageId))
            XCTAssertEqual(try store.load(package.packageId), package, "still there")
        }
        try store.save(filled)
        try store.save(draft)
        try store.remove(draft.packageId)
        XCTAssertFalse(try files().contains("coc-\(draft.packageId).json"))
        XCTAssertEqual(try store.load(filled.packageId), filled, "the order's other copy stays")
    }

    func testFailedSaveKeepsThePreviousVersion() throws {
        var package = try Golden.package("ma-filled")
        try store.save(package)
        let before = package
        package.state.contactId = nil
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        XCTAssertThrowsError(try store.save(package))
        XCTAssertEqual(try store.load(package.packageId), before)
        // the last step, the rename, fails: a folder is in the way
        let blocked = CocPackage(document: package.document, config: nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("coc-\(blocked.packageId).json"),
                                                withIntermediateDirectories: false)
        XCTAssertThrowsError(try store.save(blocked))
        XCTAssertFalse(try files().contains { $0.hasPrefix(".saving-") }, "no half-written copy left behind")
    }

    func testLeftoversOfCutOffSavesAreRemovedAtStart() throws {
        let old = folder.appendingPathComponent(".saving-old"), new = folder.appendingPathComponent(".saving-new")
        for file in [old, new] { try Data("{".utf8).write(to: file) }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)], ofItemAtPath: old.path)
        try store.save(Golden.package("ma-filled"))
        let contents = try PackageStore(folder: folder).contents()
        XCTAssertEqual(try files().filter { $0.hasPrefix(".") }, [".saving-new"], "one being written now is left alone")
        XCTAssertEqual(contents.packages.count, 1)
        XCTAssertEqual(contents.unreadable.count, 0)
    }

    func testDamagedFilesAreReportedNotHidden() throws {
        let package = try Golden.package("ma-filled")
        try store.save(package)
        try Data("{\"kind\": \"coc-pack".utf8).write(to: folder.appendingPathComponent("coc-damaged.json"))
        try Data("x".utf8).write(to: folder.appendingPathComponent("something-else.txt"))
        let contents = try store.contents()
        XCTAssertEqual(contents.packages, [package])
        XCTAssertEqual(contents.unreadable.map(\.file.lastPathComponent), ["coc-damaged.json"])
    }

    func testTimestamps() {
        let now = Date(timeIntervalSince1970: 1_798_128_000)
        XCTAssertEqual(date(timestamp: timestamp(now)), now)
        XCTAssertEqual(date(timestamp: "2026-12-24T11:00:00-05:00"), date(timestamp: "2026-12-24T16:00:00+00:00"))
        XCTAssertNil(date(timestamp: "yesterday"))
    }

    func testPackageIdCantLeaveTheFolder() throws {
        for id in ["../escape", "a/b", "", "a.b"] { XCTAssertThrowsError(try store.load(id)) }
        var json = try XCTUnwrap(Golden.json("push/ma-filled/package.json").object)
        json["package_id"] = .string("../escape")
        XCTAssertThrowsError(try store.save(CocPackage(json: .object(json))))
        XCTAssertEqual(try files(), [])
    }
}
