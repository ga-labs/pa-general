@testable import CocCore
import XCTest
@testable import CocApp

/// From CocCore's golden files, which Xcode copies into the test bundle.
func goldenPackage(_ name: String) throws -> CocPackage {
    let folder = try XCTUnwrap(Bundle(for: DownloadTests.self).resourceURL)
    return try CocPackage(data: Data(contentsOf: folder.appendingPathComponent("push/\(name)/package.json")))
}

@MainActor
final class DownloadTests: XCTestCase {
    var folder: URL!
    var library: CocLibrary!
    let downloads = Downloads()

    final class Downloads: @unchecked Sendable {
        var asked: [String] = []
        var submitted: [SubmittedCOC] = []
        var answer: Result<CocPackage, any Error> = .failure(CancellationError())
    }

    override func setUp() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("coc-library-\(UUID().uuidString)")
        self.folder = folder
        library = CocLibrary { try PackageStore(folder: folder) }
    }

    override func tearDown() async throws { try FileManager.default.removeItem(at: folder) }

    func model(_ typed: String, location: String = "ma") -> DownloadModel {
        let model = DownloadModel(library: library, location: location) { [downloads] order, location in
            downloads.asked.append("\(location) \(order.id)")
            return DownloadModel.Downloaded(package: try downloads.answer.get(), submitted: downloads.submitted)
        }
        model.typed = typed
        return model
    }

    /// A blank download of the golden MA order.
    func fresh() throws -> CocPackage {
        let golden = try goldenPackage("ma-filled")
        return CocPackage(document: golden.document, config: golden.config)
    }

    func testNothingIsSavedUntilConfirmed() async throws {
        let package = try fresh()
        downloads.answer = .success(package)
        let model = model("TST4242")
        model.find()
        XCTAssertEqual(model.step, .downloading)
        model.typed = "17"
        model.find()  // ignored: one is running
        await model.finished()
        XCTAssertEqual(downloads.asked, ["ma 4242"])
        model.typed = "4242"
        XCTAssertEqual(model.step, .confirming(package, submitted: nil))
        XCTAssertEqual(library.packages, [])

        model.back()
        XCTAssertEqual(model.step, .typing)
        XCTAssertNil(model.confirm())
        XCTAssertEqual(library.packages, [], "\"No\" saves nothing")

        model.find()
        await model.finished()
        XCTAssertEqual(model.confirm(), package.packageId)
        XCTAssertEqual(library.packages, [package])
        XCTAssertEqual(CocLibrary { [folder] in try PackageStore(folder: folder!) }.packages, [package], "after a restart")
    }

    func testOpensTheSavedCopyWithoutDownloading() async throws {
        let filled = try goldenPackage("ma-filled")
        try library.save(filled)
        let model = model("4242")
        model.find()
        XCTAssertEqual(model.step, .alreadyHere(filled))
        XCTAssertEqual(downloads.asked, [])

        // a fresh copy is a choice of its own, and leaves the filled-in one alone
        let package = try fresh()
        downloads.answer = .success(package)
        model.fetch()
        await model.finished()
        XCTAssertEqual(model.confirm(), package.packageId)
        XCTAssertEqual(library.packages.count, 2)
        XCTAssertEqual(library[filled.packageId], filled)
        XCTAssertEqual(library.newestCopy(ofOrder: "4242", location: "ma"), package)

        // the same number at another location is another order
        let ny = self.model("4242", location: "ny-sandbox")
        ny.find()
        await ny.finished()
        XCTAssertEqual(downloads.asked, ["ma 4242", "ny-sandbox 4242"])
    }

    /// "Already submitted", also when that was done on another iPad.
    func testAlreadySubmitted() async throws {
        let names = ["COC TST4242 2026-12-25 101500.pdf", "COC TST4242 2026-12-24 101500.pdf"]
        downloads.submitted = names.compactMap(SubmittedCOC.init)
        let package = try fresh()
        downloads.answer = .success(package)
        let other = model("4242")
        other.find()
        await other.finished()
        XCTAssertEqual(other.step, .confirming(package, submitted: downloads.submitted[0]))
        XCTAssertEqual(library.packages, [], "not before it is confirmed")

        // sent from this iPad: asked before the download, not once more after it
        var sent = try goldenPackage("ma-filled")
        sent.sync.status = .sent
        sent.sync.lastSentAt = "2026-12-25T15:20:00+00:00"
        sent.sync.pdf = SentPDF(fileName: names[0])
        try library.save(sent)
        let own = model("4242")
        own.find()
        XCTAssertEqual(own.step, .alreadyHere(sent))
        XCTAssertEqual(own.lastSent(sent), date(timestamp: "2026-12-25T15:20:00+00:00"))
        downloads.submitted.removeLast()
        own.fetch()
        await own.finished()
        XCTAssertEqual(own.step, .confirming(package, submitted: nil))

        // the blank copy is the newest now, but the order was still sent
        XCTAssertNotNil(own.confirm())
        XCTAssertNotNil(own.lastSent(package))
        // and after that by another iPad
        downloads.submitted.insert(try XCTUnwrap(SubmittedCOC(fileName: "COC TST4242 2026-12-26 090000.pdf")), at: 0)
        own.back()
        own.fetch()
        await own.finished()
        XCTAssertEqual(own.step, .confirming(package, submitted: downloads.submitted[0]))
    }

    func testNothingSentHereIsNotSubmitted() throws {
        for status in [Sync.Status.notSent, .partial] {
            var package = try goldenPackage("ma-filled")
            package.sync.status = status
            try library.save(package)
            XCTAssertNil(model("4242").lastSent(package))
        }
    }

    func testCompletedIsShownByTheSignersClock() throws {
        let coc = try XCTUnwrap(SubmittedCOC(fileName: "COC 35 2026-12-25 200126.pdf"))
        XCTAssert(coc.completed.contains("25") && coc.completed.contains("8:01"), coc.completed)
    }

    func testSavedCopyWithAnotherDisplayId() throws {
        try library.save(goldenPackage("ma-filled"))
        let model = model("VGCC4242")
        model.find()
        XCTAssertEqual(model.step, .typing)
        XCTAssert(model.problem?.contains("order 4242 is TST4242") == true)
    }

    func testProblems() async throws {
        let cases: [(any Error, String)] = [
            (QBenchError(status: 404, code: .qbenchRejected, message: "x"), "no order 4242 in QBench at MA"),
            (QBenchError(status: 403, code: .deviceBlocked, message: "x"), "has been blocked"),
            (QBenchError(status: nil, message: "x"), "Check the internet connection"),
            (QBenchError(status: 504, code: .qbenchUnreachable, message: "x"), "in a few minutes"),
            (DownloadError.appTooOld(needed: "2.0", installed: "1.0"), "Update it to version 2.0"),
        ]
        for (error, words) in cases {
            downloads.answer = .failure(error)
            let model = model("4242")
            model.find()
            await model.finished()
            XCTAssertEqual(model.step, .typing)
            XCTAssert(model.problem?.contains(words) == true, "\(model.problem ?? "nothing")")
            XCTAssertEqual(model.typed, "4242", "ready to try again")
        }
        downloads.asked = []
        let model = model("VGCC")
        model.find()
        XCTAssertNotNil(model.problem)
        XCTAssertEqual(downloads.asked, [])
    }

    func testAnswerAfterCancelIsIgnored() async throws {
        downloads.answer = .success(try fresh())
        let model = model("4242")
        model.find()
        model.back()
        await model.finished()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(model.step, .typing)
        XCTAssertNil(model.problem)
    }

    func testFailedSaveCanBeTriedAgain() async throws {
        let package = try fresh(), manager = FileManager.default
        downloads.answer = .success(package)
        let model = model("4242")
        model.find()
        await model.finished()
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        XCTAssertNil(model.confirm())
        XCTAssert(model.problem?.contains("could not be saved") == true)
        XCTAssertEqual(model.step, .confirming(package, submitted: nil))
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        XCTAssertEqual(model.confirm(), package.packageId)
    }
}
