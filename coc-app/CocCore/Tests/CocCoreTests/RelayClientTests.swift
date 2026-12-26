import XCTest
@testable import CocCore

/// Answers requests from a table, and remembers them.
final class FakeRelay: @unchecked Sendable {
    enum Answer {
        case json(Int, String)
        case fails(URLError.Code)
    }

    private let lock = NSLock()
    private var answers: [String: Answer]
    private var seen: [URLRequest] = []

    init(_ answers: [String: Answer]) { self.answers = answers }

    var requests: [URLRequest] { lock.withLock { seen } }
    var calls: [String] { requests.map { "\($0.httpMethod!) \($0.url!.path)" } }

    @Sendable func answer(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let answer = lock.withLock {
            seen.append(request)
            return answers["\(request.httpMethod!) \(request.url!.path)"]
        }
        switch answer {
        case .json(let status, let body):
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        case .fails(let code): throw URLError(code)
        case nil:
            XCTFail("unexpected request: \(request.httpMethod!) \(request.url!)")
            throw URLError(.badURL)
        }
    }

    func client(_ location: String = "ma") -> RelayClient {
        RelayClient(relay: URL(string: "https://relay.example.com/")!, token: "secret-token", location: location,
                    transport: { [self] in try await answer($0) })
    }
}

final class RelayClientTests: XCTestCase {
    func error<T>(_ work: () async throws -> T) async throws -> QBenchError {
        do { _ = try await work() } catch { return try XCTUnwrap(error as? QBenchError, "\(error)") }
        return try XCTUnwrap(nil, "no error")
    }

    // MARK: requests

    func testReadsAndWrites() async throws {
        let relay = FakeRelay([
            "GET /v1/ma/order/42": .json(200, #"{"id": 42, "weight": 5.0}"#),
            "GET /v1/ma/customers/7/contacts": .json(200, #"{"data": [{"id": 1}]}"#),
            "POST /v1/ma/order/42": .json(200, #"{"message": "OK"}"#),
            "POST /v1/ma/sample/9": .json(200, #"{"message": "OK"}"#),
            "POST /v1/ma/sample": .json(200, #"{"id": 100}"#),
            "POST /v1/ma/test": .json(200, #"{"id": 200}"#),
        ])
        let client = relay.client()
        let order = try await client.getOrder("42")
        XCTAssertEqual(order["weight"]?.text, "5.0", "numbers arrive as written")
        let contacts = try await client.getContacts("7")
        XCTAssertEqual(contacts.count, 1)
        try await client.updateOrder("42", ["agent2_name": .null, "agent1_name": .string("\u{e9}")])
        try await client.updateSample("9", ["ingestion_only": .bool(false), "extraction_solvent": .array([])])
        let sample = try await client.createSample(["order_id": .int(42)])
        let test = try await client.createTest(sampleId: "9", assayId: "1")
        XCTAssertEqual([sample, test], ["100", "200"])

        let bodies = relay.requests.map { $0.httpBody.map { String(decoding: $0, as: UTF8.self) } }
        XCTAssertEqual(bodies, [nil, nil, "{\"agent2_name\":null,\"agent1_name\":\"\u{e9}\"}",
                                #"{"ingestion_only":false,"extraction_solvent":[]}"#, #"{"order_id":42}"#,
                                #"{"sample_id":"9","assay_id":"1"}"#], "cleared values are sent, not left out")
        XCTAssert(relay.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer secret-token" })
        XCTAssertEqual(relay.requests[0].url?.absoluteString, "https://relay.example.com/v1/ma/order/42")
    }

    func testEnroll() async throws {
        let relay = FakeRelay(["POST /v1/enroll": .json(
            200, #"{"device_token": "abc", "device_name": "MA iPad 3", "locations": ["ma", "ny-sandbox"]}"#)])
        let url = URL(string: "https://relay.example.com")!
        let enrollment = try await RelayClient.enroll(relay: url, code: "AB12-CD34", transport: relay.answer)
        XCTAssertEqual(enrollment, Enrollment(relay: url, deviceToken: "abc", deviceName: "MA iPad 3", locations: ["ma", "ny-sandbox"]))
        XCTAssertEqual("\(enrollment)", "MA iPad 3 (ma, ny-sandbox)", "the token isn't printed")
        XCTAssertNil(relay.requests[0].value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(try JSONDecoder().decode(Enrollment.self, from: JSONEncoder().encode(enrollment)), enrollment)
    }

    func testBadAddressesAndIdsNeverLeaveTheiPad() async throws {
        let relay = FakeRelay([:])
        for id in ["", "4/2", "..", "VGCC17302", "1234567890123456789", "\u{0664}"] {
            let e = try await error { try await relay.client().getOrder(id) }
            XCTAssertEqual(e.code, .badRequest, id)
        }
        for location in ["", "MA", "../ma"] {
            let e = try await error { try await relay.client(location).getConfig() }
            XCTAssertEqual(e.code, .badRequest, location)
        }
        let open = RelayClient(relay: URL(string: "http://relay.example.com")!, token: "t", location: "ma", transport: relay.answer)
        let e = try await error { try await open.getConfig() }
        XCTAssertEqual(e.code, .badRequest)
        XCTAssertEqual(relay.calls, [])
    }

    // MARK: failures

    /// Every kind of failure, and whether a Send stops there (the rule in coc_push.py).
    func testFailures() async throws {
        func relayError(_ status: Int, _ code: String) -> FakeRelay.Answer {
            .json(status, "{\"error\": {\"code\": \"\(code)\", \"message\": \"Why\"}}")
        }
        let cases: [(FakeRelay.Answer, Int?, QBenchError.Code?, Bool)] = [
            (relayError(403, "device_blocked"), 403, .deviceBlocked, true),
            (relayError(403, "device_unknown"), 403, .deviceUnknown, true),
            (relayError(403, "location_not_allowed"), 403, .locationNotAllowed, true),
            (relayError(400, "qbench_rejected"), 400, .qbenchRejected, false),
            (relayError(404, "qbench_rejected"), 404, .qbenchRejected, false),
            (relayError(429, "qbench_rejected"), 429, .qbenchRejected, true),
            (relayError(500, "relay_error"), 500, .relayError, true),
            (relayError(502, "qbench_error"), 502, .qbenchError, true),
            (relayError(504, "qbench_unreachable"), 504, .qbenchUnreachable, true),
            (relayError(400, "code_from_the_future"), 400, nil, false),
            (.json(429, #"{"message": "Too Many Requests"}"#), 429, nil, true),  // API Gateway itself
            (.json(503, "<html>"), 503, nil, true),
            (.json(200, "<html>sign in to the Wi-Fi"), nil, nil, true),
            (.json(200, "{}"), nil, nil, true),  // created, but without an id: it may exist
            (.json(302, ""), nil, nil, true),
            (.fails(.notConnectedToInternet), nil, nil, true),
            (.fails(.timedOut), nil, nil, true),
        ]
        for (answer, status, code, stops) in cases {
            let client = FakeRelay(["POST /v1/ma/sample": answer]).client()
            let e = try await error { try await client.createSample(["a": .int(1)]) }
            XCTAssertEqual(e.status, status, "\(answer)")
            XCTAssertEqual(e.code, code, "\(answer)")
            XCTAssertEqual(e.stopsSend, stops, "\(answer)")
            XCTAssertFalse(e.message.isEmpty)
            if code != nil { XCTAssertEqual(e.localizedDescription, "Why") }
        }
    }

    /// The relay's codes are all known here.
    func testKnowsEveryCodeInTheRelay() throws {
        let relay = URL(fileURLWithPath: #filePath).appendingPathComponent("../../../../../relay/src/relay.py").standardized
        let source = try String(contentsOf: relay, encoding: .utf8)
        let codes = source.matches(of: /RelayError\([^,]+, "([a-z_]+)"/).map { String($0.1) } + ["relay_error"]
        XCTAssertGreaterThan(codes.count, 10)
        for code in codes { XCTAssertNotNil(QBenchError.Code(rawValue: code), code) }
    }

    // MARK: download

    func golden(_ name: String, config: String = "ma", changing: [String: FakeRelay.Answer] = [:]) throws -> FakeRelay {
        func text(_ path: String) throws -> String { String(decoding: try Golden.data(path), as: UTF8.self) }
        let folder = "build/\(name)", order = try Golden.json("\(folder)/order.json")
        var answers: [String: FakeRelay.Answer] = [
            "GET /v1/\(config)/config": .json(200, try text("config/\(config).json")),
            "GET /v1/\(config)/order/\(order["id"]!.text!)": .json(200, try text("\(folder)/order.json")),
        ]
        if let customer = order["customer_account_id"]?.text {
            answers["GET /v1/\(config)/customers/\(customer)"] = .json(200, try text("\(folder)/customer.json"))
            answers["GET /v1/\(config)/customers/\(customer)/contacts"] = .json(200, "{\"data\": \(try text("\(folder)/contacts.json"))}")
        }
        return FakeRelay(answers.merging(changing) { $1 })
    }

    func testDownload() async throws {
        for (name, location, order) in [("ma-with-tests", "ma", "4242"), ("ma-odd-values", "ma", "4242"), ("ny-with-tests", "ny-sandbox", "35")] {
            let relay = try golden(name, config: location)
            let (package, warnings) = try await relay.client(location).download(orderId: order, appVersion: "1.0")
            let expected = try CocDocument(json: Golden.json("build/\(name)/document.json"))
            XCTAssertEqual(package.document.order, expected.order)
            XCTAssertEqual(package.document.samples, expected.samples)
            XCTAssertEqual(warnings, try Golden.json("build/\(name)/expected.json")["warnings"]?.array?.compactMap(\.string))
            XCTAssertEqual(package.config?.json, try Golden.json("config/\(location).json"), "the config is saved as it came")
            XCTAssertEqual(package.state.status, .draft)
            XCTAssertEqual(relay.calls.first, "GET /v1/\(location)/config")
            XCTAssertEqual(relay.calls.count, 4)
        }
    }

    func testTypedOrders() async throws {
        let typed: [(String, String?, String?)] = [
            ("17302", "17302", nil), (" 17302 ", "17302", nil), ("VGCC17302", "17302", "VGCC17302"),
            ("vgcc 17302", "17302", "VGCC17302"), ("0035", "35", nil),
            ("", nil, nil), ("VGCC", nil, nil), ("17302A", nil, nil), ("VG-17302", nil, nil), ("0", nil, nil),
            ("\u{0663}5", nil, nil), ("1234567890123456789", nil, nil),
        ]
        for (text, id, displayId) in typed {
            XCTAssertEqual(OrderReference(typed: text)?.id, id, text)
            XCTAssertEqual(OrderReference(typed: text)?.displayId, displayId, text)
        }
        for good in ["4242", "tst4242"] {
            let result = try await golden("ma-new-order").client().download(OrderReference(typed: good)!, appVersion: "1.0")
            XCTAssertEqual(result.package.document.order.displayId, "TST4242")
        }
        do {
            _ = try await golden("ma-new-order").client().download(OrderReference(typed: "VGCC4242")!, appVersion: "1.0")
            XCTFail("accepted another display id")
        } catch {
            XCTAssertEqual(error as? DownloadError,
                           .mismatch("You typed VGCC4242, but order 4242 is TST4242. Check the order number."))
        }
    }

    func testOrderWithoutACustomer() async throws {
        let relay = try golden("ma-new-order", changing: ["GET /v1/ma/order/4242": .json(200, #"{"id": 4242, "customer_account_id": null}"#)])
        let (package, warnings) = try await relay.client().download(orderId: "4242", appVersion: "1.0")
        XCTAssertEqual(package.document.order.customer.contacts, [])
        XCTAssertEqual(warnings.count, 1)
        XCTAssertEqual(relay.calls.count, 2)
    }

    func testDownloadFailsAsAWhole() async throws {
        for path in ["config", "order/4242", "customers/77", "customers/77/contacts"] {
            let relay = try golden("ma-new-order", changing: ["GET /v1/ma/\(path)": .fails(.networkConnectionLost)])
            let e = try await error { try await relay.client().download(orderId: "4242", appVersion: "1.0") }
            XCTAssertNil(e.status, path)
        }
    }

    func testSubmittedCOCs() async throws {
        let list = #"{"count": 5, "data": [{"file_name": "COC 42 2026-12-24 090000.pdf", "notes": "Chain of Custody from the iPad"}, "#
            + #"{"file_name": "COC VGCC42 2026-12-25 200126.pdf"}, {"file_name": "COC 42 draft.pdf"}, {"file_name": "COC 42 2026-13-45 996199.pdf"}, "#
            + #"{"file_name": "results 2026-12-25 200126.pdf"}]}"#
        let path = "GET /v1/ma/order/42/attachments"
        let found = try await FakeRelay([path: .json(200, list)]).client().submittedCOCs(ofOrder: "42")
        XCTAssertEqual(found.map(\.fileName), ["COC VGCC42 2026-12-25 200126.pdf", "COC 42 2026-12-24 090000.pdf"], "newest first")
        XCTAssertEqual(found.first?.completedAt, date(timestamp: "2026-12-25T20:01:26+00:00"))
        let none = try await FakeRelay([path: .json(200, #"{"count": 0, "data": []}"#)]).client().submittedCOCs(ofOrder: "42")
        XCTAssertEqual(none, [])
        let failed = try await error { try await FakeRelay([path: .fails(.notConnectedToInternet)]).client().submittedCOCs(ofOrder: "42") }
        XCTAssertNil(failed.status, "not taken for \"nothing was sent\"")
    }

    /// The name that Send gives is the name that is looked for.
    func testRecognizesItsOwnPDFs() throws {
        for name in ["ma-filled", "ny-filled"] {
            XCTAssertNotNil(SubmittedCOC(fileName: try Golden.package(name).pdfName), name)
        }
    }

    func testAppVersion() async throws {
        // the newer config also holds a field type this version doesn't know: the answer must still be "update"
        func config(needing version: String) -> FakeRelay.Answer {
            .json(200, "{\"min_app_version\": \"\(version)\", \"form\": {\"sections\": [{\"type\": \"hologram\"}]}}")
        }
        for (needed, installed) in [("1.1", "1.0"), ("2.0", "1.9.9"), ("1.10", "1.9"), ("1.0.1", "1.0")] {
            let relay = FakeRelay(["GET /v1/ma/config": config(needing: needed)])
            do {
                _ = try await relay.client().download(orderId: "4242", appVersion: installed)
                XCTFail("\(installed) accepted a config for \(needed)")
            } catch {
                XCTAssertEqual(error as? DownloadError, .appTooOld(needed: needed, installed: installed))
            }
            XCTAssertEqual(relay.calls.count, 1)
        }
        for installed in ["1", "1.0", "1.0.0", "1.0.1", "2.0", "10.0"] {  // golden configs need 1.0
            _ = try await golden("ma-new-order").client().download(orderId: "4242", appVersion: installed)
        }
        do {
            _ = try await FakeRelay(["GET /v1/ma/config": config(needing: "soon")]).client().download(orderId: "1", appVersion: "1.0")
            XCTFail("accepted a config without a usable version")
        } catch { XCTAssertEqual((error as? ModelError)?.path, "config.min_app_version") }
    }

    func testAnswersForSomethingElseAreRefused() async throws {
        let ny = String(decoding: try Golden.data("config/ny-sandbox.json"), as: UTF8.self)
        for changing in ["GET /v1/ma/config": FakeRelay.Answer.json(200, ny), "GET /v1/ma/order/4242": .json(200, #"{"id": 4243}"#)] {
            let relay = try golden("ma-new-order", changing: [changing.key: changing.value])
            do {
                _ = try await relay.client().download(orderId: "4242", appVersion: "1.0")
                XCTFail("accepted \(changing.key)")
            } catch {
                guard case .mismatch = error as? DownloadError else { XCTFail("\(error)"); continue }
            }
        }
    }
}
