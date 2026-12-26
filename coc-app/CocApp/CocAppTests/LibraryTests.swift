@testable import CocCore
import XCTest
@testable import CocApp

@MainActor
final class LibraryTests: XCTestCase {
    var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("coc-library-\(UUID().uuidString)")
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }  // not every test makes it

    func library() -> CocLibrary { CocLibrary { [folder] in try PackageStore(folder: folder!) } }

    func testStatus() throws {
        var package = try goldenPackage("ma-filled")
        let expected: [(Sync.Status, SendStatus, Bool)] = [
            (.notSent, .readyToSend, false), (.sending, .partlySent, false), (.partial, .partlySent, false),
            (.sent, .sent, true), (.sentWithConflicts, .sentWithConflicts, true),
        ]
        for (sync, status, isDone) in expected {
            package.sync.status = sync
            XCTAssertEqual(package.sendStatus, status)
            XCTAssertEqual(package.sendStatus.isDone, isDone, "\(sync)")
        }
        XCTAssertEqual(try goldenPackage("ma-refused-draft").sendStatus, .inProgress)
        XCTAssertEqual(try goldenPackage("ma-resend-after-drop").sendStatus, .partlySent)
        XCTAssertNotNil(package.downloadedAt)
    }

    /// Saving changes the list without reading the files again: it must come to the same.
    func testListAfterSavingIsWhatIsOnDisk() throws {
        let golden = try goldenPackage("ma-filled"), library = library()
        var copies = ["2026-12-24T12:00:00+00:00", "2026-12-26T12:00:00+00:00", "2026-12-25T12:00:00+00:00"].map {
            CocPackage(document: golden.document, config: golden.config, createdAt: $0)
        }
        for package in copies { try library.save(package) }
        XCTAssertEqual(library.packages, [copies[1], copies[2], copies[0]])
        XCTAssertEqual(library.packages.map(library.isOlderCopy), [false, true, true])

        copies[2].sync.status = .sent
        try library.save(copies[2])
        XCTAssertEqual(library.packages, [copies[1], copies[2], copies[0]])
        XCTAssertEqual(library.packages, self.library().packages)
    }

    func testRemove() throws {
        let golden = try goldenPackage("ma-filled"), library = library()
        let old = CocPackage(document: golden.document, config: golden.config, createdAt: "2026-12-24T12:00:00+00:00")
        let new = CocPackage(document: golden.document, config: golden.config, createdAt: "2026-12-25T12:00:00+00:00")
        try library.save(old)
        try library.save(new)
        try library.remove(new)
        XCTAssertEqual(library.packages, [old])
        XCTAssertFalse(library.isOlderCopy(old), "the newest that is left")
        XCTAssertEqual(self.library().packages, [old], "gone from the iPad too")

        try library.save(golden)
        XCTAssertThrowsError(try library.remove(golden), "finalized")
        XCTAssertEqual(library.packages, self.library().packages)
        XCTAssertNotNil(library[golden.packageId])
    }

    /// Archived so long ago that it may be deleted.
    func expired() throws -> CocPackage {
        var package = try goldenPackage("ma-filled")
        package.sync.status = .sent
        package.sync.pdf = SentPDF(fileName: "COC.pdf")
        package.sync.pdf?.attachedAt = "2026-01-01T12:00:00+00:00"
        package.archive(at: Date(timeIntervalSinceNow: -91 * 86_400))
        return package
    }

    func testArchiveAndPutBack() throws {
        let library = library(), package = try expired()
        try library.save(package)
        XCTAssertEqual(library.archived, [package])
        try library.putBack(package)
        XCTAssertEqual(library.archived, [])
        XCTAssertEqual(library.packages.count, 1)
        try library.archive(library.packages[0])
        XCTAssertEqual(library.archived.map(\.packageId), [package.packageId])
        XCTAssertFalse(library.archived[0].hasExpired())
        XCTAssertEqual(self.library().archived, library.archived, "on the iPad too")
    }

    func testExpiredIsDeletedOnlyWhenItsPDFIsOnTheOrder() async throws {
        let library = library(), package = try expired(), id = package.packageId
        try library.save(package)
        var recent = try goldenPackage("ny-filled")
        recent.sync = package.sync
        recent.sync.archivedAt = timestamp()
        try library.save(recent)

        await library.removeExpired { _ in throw CancellationError() }
        XCTAssertEqual(library.packages.count, 2, "no connection")
        XCTAssertNil(library.notDeleted[id])
        await library.removeExpired { _ in false }
        XCTAssertEqual(library.packages.count, 2)
        XCTAssert(library.notDeleted[id]?.contains("no longer on the order") == true)
        await library.removeExpired(isOpen: { $0 == id }) { _ in true }
        XCTAssertEqual(library.packages.count, 2, "on screen")
        XCTAssertNil(library.notDeleted[id], "found after all")

        var asked: [String] = []
        await library.removeExpired { asked.append($0.packageId); return true }
        XCTAssertEqual(asked, [id], "the other one's time isn't over")
        XCTAssertEqual(library.packages, [recent])
        XCTAssertEqual(self.library().packages, [recent])
    }

    func testPutBackWhileItsPDFIsLookedUp() async throws {
        let library = library(), package = try expired()
        try library.save(package)
        await library.removeExpired { _ in
            try await MainActor.run { try library.putBack(package) }
            return true
        }
        XCTAssertEqual(library.packages.map(\.isArchived), [false])
        XCTAssertEqual(self.library().packages, library.packages)
    }

    func testChangedAfterFinalizingIsNotDeleted() async throws {
        let library = library()
        var package = try expired()
        package.state.contactId = nil
        try library.save(package)
        await library.removeExpired { _ in XCTFail("asked"); return true }
        XCTAssertEqual(library.packages, [package])
        XCTAssertNotNil(library.notDeleted[package.packageId])
    }

    func testOtherOrdersAreNotOlderCopies() throws {
        let library = library()
        for name in ["ma-filled", "ny-filled"] { try library.save(goldenPackage(name)) }
        XCTAssertEqual(library.packages.map(library.isOlderCopy), [false, false])
    }

    func testDamagedFileIsShownAndTheRestStillWorks() throws {
        let library = library()
        try library.save(goldenPackage("ma-filled"))
        let file = folder.appendingPathComponent("coc-damaged.json")
        try Data("{\"kind\": \"coc-pack".utf8).write(to: file)
        library.load()
        XCTAssertEqual(library.packages.count, 1)
        XCTAssertEqual(library.unreadable.map(\.name), ["coc-damaged.json"])
        XCTAssertFalse(library.unreadable[0].reason.isEmpty)
        XCTAssertEqual(try Data(contentsOf: library.unreadable[0].file), Data("{\"kind\": \"coc-pack".utf8), "can be exported as it is")
        XCTAssert(FileManager.default.fileExists(atPath: file.path), "never removed")
    }

    func testFolderThatCantBeOpened() throws {
        try Data().write(to: folder)  // a file in its place
        let library = library()
        XCTAssertNotNil(library.problem)
        try FileManager.default.removeItem(at: folder)
        library.load()
        XCTAssertNil(library.problem)
    }
}
