@testable import CocCore
import XCTest
@testable import CocApp

@MainActor
final class SendTests: XCTestCase {
    /// Answers with these, in order.
    final class Outcomes: @unchecked Sendable {
        var left: [Attempt.Result]
        private(set) var dryRuns: [Bool] = []
        init(_ left: [Attempt.Result]) { self.left = left }

        @Sendable func send(_ package: CocPackage, dryRun: Bool, log: @escaping @Sendable (String) -> Void) async -> Pusher.Outcome {
            dryRuns.append(dryRun)
            var attempt = Attempt(startedAt: "", dryRun: dryRun, configVersion: nil)
            attempt.result = left.removeFirst()
            var package = package
            if !dryRun {
                package.sync.status = attempt.result == .sent ? .sent : .partial
                log("done")
            }
            return Pusher.Outcome(package: package, attempt: attempt, saveError: nil)
        }
    }

    func testReviewThenSend() async throws {
        let package = try goldenPackage("ny-filled"), outcomes = Outcomes([.sent, .interrupted, .sent, .sent])
        var saved: [CocPackage] = []
        let editor = CocEditor(package) { saved.append($0) }
        let model = SendModel(package, send: outcomes.send, sent: editor.adopt)
        await model.start()
        XCTAssertEqual(outcomes.dryRuns, [], "not before the review")
        await model.check()
        XCTAssertEqual(saved, [], "a review changes nothing")
        await model.start()
        XCTAssertEqual(editor.package.sendStatus, .partlySent)
        XCTAssertEqual(saved.count, 1)
        await model.start()
        XCTAssertEqual(outcomes.dryRuns.count, 2, "review again first")
        await model.check()
        await model.start()
        XCTAssertEqual(outcomes.dryRuns, [true, false, true, false])
        XCTAssertEqual(editor.package.sendStatus, .sent)
        XCTAssertEqual(saved.last, editor.package)
    }

    func testRefusedOrUnreachableIsNotSent() async throws {
        for result in [Attempt.Result.refused, .interrupted] {
            let outcomes = Outcomes([result])
            let model = SendModel(try goldenPackage("ny-filled"), send: outcomes.send) { _ in XCTFail("saved") }
            await model.check()
            await model.start()
            XCTAssertEqual(outcomes.dryRuns, [true])
        }
    }

    /// Before anything goes over the network.
    func testWhatIsNeverSent() async throws {
        let relay = try XCTUnwrap(URL(string: "https://relay.example.invalid"))
        let enrollment = Enrollment(relay: relay, deviceToken: "t", deviceName: "Test iPad", locations: ["ma"])
        var changed = try goldenPackage("ma-filled")
        changed.state.contactId = nil
        for package in [changed, try goldenPackage("ny-filled")] {
            let outcome = await SendModel.live(enrollment)(package, false) { _ in }
            XCTAssertEqual(outcome.attempt.result, .refused)
            XCTAssertEqual(outcome.package, package)
        }
    }

    func testOnlyWhatWasSentIsAdopted() throws {
        let editor = CocEditor(try goldenPackage("ny-filled")) { _ in XCTFail("saved") }
        editor.adopt(try goldenPackage("ma-filled"))
        XCTAssertEqual(editor.package, try goldenPackage("ny-filled"))
    }

    func testReadableLines() throws {
        let package = try goldenPackage("ny-filled"), rest = "changed in QBench since download (was \"a: b\", now empty); iPad value \"c\" not sent"
        XCTAssertEqual(package.readable("order email_to: \(rest)"), "Email: \(rest)")
        XCTAssert(package.readable("sample 199 lab_weight_g: \(rest)").hasSuffix(", Lab Weight (g): \(rest)"))
        XCTAssert(package.readable("sample 199 lab_weight_g: \(rest)").hasPrefix("T-Item 199"))
        XCTAssertEqual(package.readable("sample 7 is no longer on order 35"), "sample 7 is no longer on order 35")
        XCTAssertEqual(package.leftBySend, [])
    }
}
