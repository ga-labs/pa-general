import XCTest
@testable import CocCore

/// The PDF as the last step of a send.
final class SendPDFTests: XCTestCase {
    var package: CocPackage!

    func send(_ fake: FakeQBench, dryRun: Bool = false) async throws -> Attempt {
        var pdf = try XCTUnwrap(PDFToAttach(package, client: fake))
        pdf.wait = {}
        let outcome = await Pusher.push(package, client: fake, pdf: pdf, dryRun: dryRun, save: { _ in })
        XCTAssertNil(outcome.saveError)
        // as after closing the app
        package = try CocPackage(json: JSONValue(data: outcome.package.json.data(pretty: true)))
        return outcome.attempt
    }

    func fresh(_ failures: [Int: FakeQBench.Failure] = [:]) throws -> FakeQBench {
        package = try Golden.package("ny-filled")
        return FakeQBench(try Golden.json("push/ny-filled/order.json"), failing: failures)
    }

    func testLastAndOnce() async throws {
        let fake = try fresh(), original = package!
        let review = try await send(fake, dryRun: true)
        XCTAssertEqual(review.planned.last, "attach \(package.pdfName)")
        XCTAssertEqual(fake.writes, 0)
        XCTAssertEqual(package, original)

        let first = try await send(fake)
        XCTAssertEqual(first.result, .sent)
        XCTAssertEqual(first.json["done"]?["pdf_attached"], .bool(true))
        XCTAssertEqual(fake.calls.last?["call"], .string("upload"))
        XCTAssertEqual(Array(fake.attached.keys), [original.pdfName])
        XCTAssert(fake.attached.values.first!.starts(with: Data("%PDF".utf8)))
        XCTAssertNotNil(package.sync.pdf?.attachedAt)
        XCTAssertFalse(package.wasChangedAfterFinalizing)

        let writes = fake.writes
        let again = try await send(fake)
        XCTAssertEqual(again.result, .sent)
        XCTAssertNil(again.done.pdfAttached)
        XCTAssertEqual(fake.writes, writes)
    }

    /// The laptop fallback: a copy of the package was sent with coc_push.py, which attaches no PDF and tells the iPad
    /// nothing. Sending from the iPad afterwards only adds the PDF, also when the iPad had sent a part before.
    func testAfterSendingFromALaptop() async throws {
        for before in [nil, 3] {
            let fake = try fresh(before.map { [$0: .down] } ?? [:])
            if before != nil {
                let cutOff = try await send(fake)
                XCTAssertEqual(cutOff.result, .interrupted)
            }
            let exported = try CocPackage(data: package.json.data(pretty: true))
            let laptop = await Pusher.push(exported, client: fake, save: { _ in })
            XCTAssertEqual(laptop.attempt.result, .sent)
            let state = fake.finalState, writes = fake.writes
            XCTAssertEqual(fake.attached, [:])

            let review = try await send(fake, dryRun: true)
            XCTAssertEqual(review.planned, ["attach \(package.pdfName)"])
            let iPad = try await send(fake)
            XCTAssertEqual(iPad.result, .sent)
            XCTAssertEqual(iPad.conflicts, [])
            XCTAssertEqual(fake.writes, writes + 2, "the link and the file")
            XCTAssertEqual(fake.finalState, state)
            XCTAssertEqual(fake.attached.count, 1)
            XCTAssert(package.isComplete)
        }
    }

    /// Every write of a send failing once, in every way: after sending again there is one PDF, and all data.
    func testEveryFailure() async throws {
        let clean = try fresh()
        _ = try await send(clean)
        for number in 1...clean.writes {
            for failure in FakeQBench.Failure.allCases {
                let fake = try fresh([number: failure]), what = "write \(number) \(failure)"
                fake.looksBeforeListed = 2
                let first = try await send(fake)
                if number < clean.writes - 1 { XCTAssertEqual(fake.count("upload"), 0, "\(what): not before the data is in") }
                // a lost upload is found on the order
                XCTAssertEqual(first.result == .sent, number == clean.writes && failure == .lost, what)
                if first.result != .sent {
                    let again = try await send(fake)
                    XCTAssertEqual(again.result, .sent, what)
                }
                XCTAssertEqual(fake.count("upload"), 1, what)
                XCTAssertEqual(fake.finalState, clean.finalState, what)
                XCTAssertNotNil(package.sync.pdf?.attachedAt, what)
            }
        }
    }

    /// The answer was lost and QBench was slow to list the file: the next send finds it.
    func testFoundByTheNextSend() async throws {
        let clean = try fresh()
        _ = try await send(clean)
        let fake = try fresh([clean.writes: .lost])
        fake.looksBeforeListed = 9
        let first = try await send(fake)
        XCTAssertEqual(first.result, .interrupted)
        XCTAssertNotNil(first.stoppedBy)
        XCTAssertEqual(package.sync.status, .partial)
        XCTAssertNotNil(package.sync.pdf?.triedAt)
        let again = try await send(fake)
        XCTAssertEqual(again.result, .sent)
        XCTAssertEqual(fake.count("upload"), 1)
    }

    func testConflictsDontKeepItBack() async throws {
        package = try Golden.package("ma-conflicts")
        let fake = FakeQBench(try Golden.json("push/ma-conflicts/order.json"))
        let attempt = try await send(fake)
        XCTAssertEqual(attempt.result, .sentWithConflicts)
        XCTAssertEqual(fake.attached.count, 1)
    }

    func testRequests() async throws {
        let relay = FakeRelay([
            "GET /v1/ma/order/42/attachments": .json(200, #"{"count": 1, "data": [{"id": 1, "file_name": "COC 42.pdf"}]}"#),
            "POST /v1/ma/order/42/attachments": .json(200, #"{"url": "https://files.example.com/x?Signature=a%2Bb%3D"}"#),
            "PUT /x": .json(200, ""),
        ])
        let client = relay.client()
        let isThere = try await client.isAttached("COC 42.pdf", toOrder: "42"), other = try await client.isAttached("COC 4.pdf", toOrder: "42")
        XCTAssert(isThere)
        XCTAssertFalse(other)
        let link = try await client.attachmentLink("COC 42.pdf", toOrder: "42")
        try await client.upload(Data("%PDF".utf8), to: link)
        let put = try XCTUnwrap(relay.requests.last)
        XCTAssertEqual(put.url?.absoluteString, "https://files.example.com/x?Signature=a%2Bb%3D")
        XCTAssertEqual(put.httpBody, Data("%PDF".utf8))
        XCTAssertNil(put.value(forHTTPHeaderField: "Authorization"), "the token is for the relay only")
        XCTAssertNil(put.value(forHTTPHeaderField: "Content-Type"))

        let bad = FakeRelay(["POST /v1/ma/order/42/attachments": .json(200, #"{"url": "http://files.example.com/x"}"#), "PUT /x": .json(403, "")])
        do { _ = try await bad.client().attachmentLink("a.pdf", toOrder: "42"); XCTFail("not encrypted") } catch {}
        do { try await bad.client().upload(Data(), to: link); XCTFail("refused") } catch let error as QBenchError { XCTAssertEqual(error.status, 403) }
    }

    /// The relay only takes plain names.
    func testFileName() throws {
        package = try Golden.package("ny-filled")
        XCTAssertNotNil(package.pdfName.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9 ._()-]{0,150}\.pdf/))
    }
}
