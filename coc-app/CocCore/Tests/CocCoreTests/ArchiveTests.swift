@testable import CocCore
import XCTest

final class ArchiveTests: XCTestCase {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    func after(_ days: Double) -> Date { start.addingTimeInterval(days * 86_400) }

    func complete(_ status: Sync.Status = .sent) throws -> CocPackage {
        var package = try Golden.package("ma-filled")
        package.sync.status = status
        package.sync.pdf = SentPDF(fileName: "COC.pdf")
        package.sync.pdf?.attachedAt = "2026-12-25T12:00:00+00:00"
        return package
    }

    func testOnlyWhatIsCompletelyInQBench() throws {
        for status in [Sync.Status.notSent, .sending, .partial, .sent, .sentWithConflicts] {
            var package = try complete(status)
            package.archive(at: start)
            XCTAssertEqual(package.isArchived, status == .sent || status == .sentWithConflicts, "\(status)")
        }
        var package = try complete()
        package.sync.pdf?.attachedAt = nil
        package.archive(at: start)
        XCTAssertFalse(package.isArchived, "without its PDF")
        package.sync.pdf = nil  // sent with coc_push.py
        package.archive(at: start)
        XCTAssertFalse(package.isArchived)
    }

    func testNinetyDaysAndPuttingBack() throws {
        let before = try complete()
        var package = before
        package.archive(at: start)
        package.archive(at: after(50))
        XCTAssertEqual(package.archivedUntil, after(90), "archiving twice doesn't start over")
        XCTAssertFalse(package.hasExpired(at: after(89.99)))
        XCTAssert(package.hasExpired(at: after(90)))
        XCTAssertFalse(package.wasChangedAfterFinalizing, "the archive isn't part of what was signed")
        XCTAssertEqual(try CocPackage(data: package.json.data(pretty: true)), package)

        package.putBack()
        XCTAssertEqual(package, before, "as if it had never been archived")
        XCTAssertFalse(package.hasExpired(at: after(900)))
        package.archive(at: after(80))
        XCTAssertEqual(package.archivedUntil, after(170))
        package.sync.archivedAt = "yesterday"
        XCTAssertFalse(package.hasExpired(at: after(900)), "a date that can't be read deletes nothing")
    }

    func testOnlyExpiredFilesAreDeleted() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("coc-archive-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try PackageStore(folder: folder)
        var package = try complete()
        let id = package.packageId
        func isKept(_ package: CocPackage, at now: Date, _ why: String) throws {
            try store.save(package)
            XCTAssertThrowsError(try store.removeExpired(id, at: now), why)
            XCTAssertEqual(try store.load(id), package, why)
        }
        try isKept(package, at: after(900), "never archived")
        package.archive(at: start)
        try isKept(package, at: after(89), "too early")
        var changed = package
        changed.state.contactId = nil
        try isKept(changed, at: after(90), "not what was finalized")
        var partial = package
        partial.sync.status = .partial
        try isKept(partial, at: after(90), "not complete")

        try store.save(package)
        XCTAssertThrowsError(try store.remove(id), "swiping never deletes a sent COC")
        try store.removeExpired(id, at: after(90))
        XCTAssertEqual(try store.contents().packages, [])
    }
}
