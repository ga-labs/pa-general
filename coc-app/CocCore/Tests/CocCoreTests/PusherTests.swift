import XCTest
@testable import CocCore

final class PusherTests: XCTestCase {
    func config(_ name: String = "ma") throws -> LocationConfig { try LocationConfig(json: Golden.json("config/\(name).json")) }

    func order(_ name: String = "ma-filled") throws -> JSONValue { try Golden.json("push/\(name)/order.json") }

    /// Sends, updates the package, and returns the attempt with every saved copy.
    func send(_ package: inout CocPackage, _ client: FakeQBench, dryRun: Bool = false,
              allowDraft: Bool = false) async throws -> (attempt: Attempt, saves: [CocPackage]) {
        let saves = Saves()
        let outcome = await Pusher.push(package, client: client, configIfMissing: try config(), dryRun: dryRun,
                                        allowDraft: allowDraft, save: saves.add)
        XCTAssertNil(outcome.saveError)
        package = outcome.package
        if !dryRun { XCTAssertEqual(saves.all.last, package, "the final state is saved") }
        return (outcome.attempt, saves.all)
    }

    final class Saves: @unchecked Sendable {
        var all: [CocPackage] = []
        @Sendable func add(_ package: CocPackage) throws { all.append(package) }
    }

    /// One field changed in a JSON object.
    func changing(_ json: JSONValue, _ field: String, _ value: JSONValue) -> JSONValue {
        var object = json.object!
        object[field] = value
        return .object(object)
    }

    // MARK: against coc_push.py

    /// Every golden push case: the same planned calls in a dry run, and the same calls and result in a real send.
    func testSameCallsAsPython() async throws {
        func counts(_ lines: (String) -> Int) -> [Int] { ["problems", "conflicts", "errors", "notes"].map(lines) }
        for name in try Golden.cases("push") {
            let expected = try Golden.json("push/\(name)/expected.json"), original = try Golden.package(name)
            let missing = try config(XCTUnwrap(expected["config"]?.string))
            for (mode, dryRun) in [("dry_run", true), ("send", false)] {
                let golden = try XCTUnwrap(expected[mode]), fake = try FakeQBench(order(name))
                let outcome = await Pusher.push(original, client: fake, configIfMissing: missing, dryRun: dryRun, save: { _ in })
                let attempt = outcome.attempt, json = attempt.json, what = "\(name) \(mode)"
                XCTAssertEqual(json["result"], golden["result"], what)
                XCTAssertEqual(json["done"], golden["done"], what)
                let lines = ["problems": attempt.problems, "conflicts": attempt.conflicts, "errors": attempt.errors, "notes": attempt.notes]
                XCTAssertEqual(counts { lines[$0]!.count }, counts { golden[$0]!.array!.count }, "\(what): \(lines)")
                if dryRun {
                    XCTAssertEqual(attempt.planned, golden["planned"]?.array?.compactMap(\.string), what)
                    XCTAssertEqual(outcome.package, original, "\(what) changes nothing")
                    XCTAssertEqual(fake.writes, 0)
                } else {
                    XCTAssertEqual(fake.calls, golden["calls"]?.array, what)
                    for key in ["status", "new_sample_ids", "created_tests"] {
                        XCTAssertEqual(outcome.package.sync.json[key], golden["sync"]?[key], "\(what) \(key)")
                    }
                }
            }
        }
    }

    // MARK: sending again

    func testSendingAgainWritesNothing() async throws {
        var package = try Golden.package("ma-filled")
        let fake = try FakeQBench(order())
        let first = try await send(&package, fake)
        XCTAssertEqual(first.attempt.result, .sent)
        XCTAssertGreaterThanOrEqual(first.saves.count, 2 + 1 + 14, "start, end, the sample and each test")
        XCTAssertEqual(first.saves.first?.sync.status, .sending)
        XCTAssertNotNil(package.sync.lastSentAt)
        let writes = fake.writes
        let again = try await send(&package, fake)
        XCTAssertEqual(again.attempt.result, .sent)
        XCTAssertEqual(fake.writes, writes)
        XCTAssertEqual(package.sync.attempts.count, 2)
        XCTAssertEqual(package.sync.attempts[0]["config_version"], .string("20261224T000000Z"))
    }

    /// Every write of the send failing in every way: sending again always ends where an undisturbed send
    /// does, with nothing twice. Also when the app was killed at the failure and starts from the last save.
    func testAnyFailureThenSendAgain() async throws {
        for name in ["ma-filled", "ny-filled", "ma-cleared"] {
            var undisturbed = try Golden.package(name)
            let expected = try FakeQBench(order(name))
            _ = try await send(&undisturbed, expected)
            for write in 1...expected.writes {
                for failure in FakeQBench.Failure.allCases {
                    for killed in [false, true] {
                        let what = "\(name), write \(write) \(failure)\(killed ? ", killed" : "")"
                        var package = try Golden.package(name)
                        let fake = try FakeQBench(order(name), failing: [write: failure])
                        let first = try await send(&package, fake)
                        XCTAssertEqual(first.attempt.result, failure == .reject ? .partial : .interrupted, what)
                        XCTAssertEqual(first.attempt.errors.count, failure == .reject ? 1 : 0, what)
                        if failure == .reject {
                            // a turned-down new sample can't get its tests either; everything else is still sent
                            let skipped = first.attempt.errors[0].hasPrefix("create sample") ? expected.writes - fake.writes : 0
                            XCTAssertEqual(fake.writes, expected.writes - skipped, what)
                        } else {
                            XCTAssertEqual(fake.writes, write, "\(what): stops there")
                            XCTAssertNotNil(first.attempt.error, what)
                        }
                        if killed { package = first.saves[first.saves.count - 2] }
                        let second = try await send(&package, fake)
                        XCTAssertEqual(second.attempt.result, .sent, "\(what): \(second.attempt)")
                        XCTAssertEqual(fake.finalState, expected.finalState, what)
                        XCTAssertEqual(fake.count("create_sample"), expected.count("create_sample"), what)
                        XCTAssertEqual(fake.count("create_test"), expected.count("create_test"), what)
                        XCTAssertEqual(package.sync.newSampleIds.count, package.state.newSamples.count, what)
                    }
                }
            }
        }
    }

    func testStatusAfterAFailure() async throws {
        var package = try Golden.package("ma-filled")
        _ = try await send(&package, FakeQBench(order(), failing: [1: .down]))
        XCTAssertEqual(package.sync.status, .notSent, "dropped before the first write")
        package = try Golden.package("ma-filled")
        _ = try await send(&package, FakeQBench(order(), failing: [2: .down]))
        XCTAssertEqual(package.sync.status, .partial)
        // the only change is turned down: nothing was sent (coc_push.py says partial here)
        package = try Golden.package("ma-nothing-edited")
        package.state.samples["9001"] = SampleEntry(fields: ["net_weight_g": "3"], requestedColumns: ["Potency"])
        let attempt = try await send(&package, FakeQBench(order("ma-nothing-edited"), failing: [1: .reject])).attempt
        XCTAssertEqual(attempt.done, Attempt.Done())
        XCTAssertEqual(package.sync.status, .notSent)
    }

    func testLostCreateIsFoundAgain() async throws {
        var package = try Golden.package("ma-filled")
        let fake = try FakeQBench(order(), failing: [3: .lost])
        _ = try await send(&package, fake)
        XCTAssert(package.sync.newSampleIds.isEmpty)
        let again = try await send(&package, fake)
        XCTAssertEqual(fake.count("create_sample"), 1)
        XCTAssert(again.attempt.notes.contains { $0.contains("already on the order") })
    }

    // MARK: refusals and conflicts

    func testRefusedBeforeAnyCall() async throws {
        func refusal(_ package: CocPackage, _ words: String, line: UInt = #line) async throws {
            var package = package
            let fake = try FakeQBench(order()), before = package.sync.status
            let attempt = try await send(&package, fake).attempt
            XCTAssertEqual(attempt.result, .refused, line: line)
            XCTAssertEqual(attempt.problems.count, 1, "\(attempt.problems)", line: line)
            XCTAssert(attempt.problems.first?.contains(words) == true, "\(attempt.problems)", line: line)
            XCTAssertEqual(fake.writes, 0, line: line)
            XCTAssertEqual(package.sync.status, before, line: line)
        }
        let good = try Golden.package("ma-filled")
        var package = good
        package.state.status = .draft
        try await refusal(package, "not finalized")
        let allowed = try await send(&package, FakeQBench(order()), allowDraft: true).attempt
        XCTAssertEqual(allowed.result, .sent)

        package = good
        package.state.contactId = "99"
        try await refusal(package, "contact 99")
        package = good
        package.state.newSamples[0].fields.set("metrc_sample_id", to: " ")
        try await refusal(package, "metrc_sample_id is required")
        for weight in ["four", "4,5", "nan", "inf", "0x10", "1_000", "1 2"] {
            package = good
            package.state.samples["9001"]?.fields.set("net_weight_g", to: weight)
            try await refusal(package, "must be a number")
        }

        // a ticked column that creates nothing
        var json = try XCTUnwrap(Golden.json("config/ma.json").object)
        json["assay_columns"] = .array(json["assay_columns"]!.array!.map { column in
            column["key"] == .string("Heavy Metals") ? changing(column, "create_assay_ids", .array([])) : column
        })
        let config = try LocationConfig(json: .object(json))
        package = CocPackage(document: good.document, config: config)
        package.state = good.state
        try await refusal(package, "no create_assay_ids")

        // neither in the package nor given
        let none = await Pusher.push(CocPackage(document: good.document, config: nil), client: try FakeQBench(order()), save: { _ in })
        XCTAssertEqual(none.attempt.result, .refused)
    }

    func testValuesChangedInQBenchAreKept() async throws {
        var package = try Golden.package("ma-conflicts")
        let fake = try FakeQBench(order("ma-conflicts"))
        let attempt = try await send(&package, fake).attempt
        XCTAssertEqual(attempt.result, .sentWithConflicts)
        XCTAssertEqual(package.sync.status, .sentWithConflicts)
        XCTAssertEqual(fake.order["agent1_name"]?.text, "Someone Else")
        XCTAssertEqual(fake.samples[0]["net_weight_g"]?.text, "9.9")
        XCTAssert(attempt.conflicts.contains("sample 9001 net_weight_g: changed in QBench since download "
            + "(was \"4.3\", now \"9.9\"); iPad value \"4.5\" not sent"), "\(attempt.conflicts)")
    }

    // MARK: contacts

    func testChosenContact() async throws {
        func sent(_ contact: String?, order changes: JSONObject = [:], downloadedAfter: Bool = false) async throws
            -> (attempt: Attempt, fake: FakeQBench) {
            var order = try order("ma-nothing-edited")
            for (field, value) in changes { order = changing(order, field, value) }
            var document = try Golden.package("ma-nothing-edited").document.json
            if downloadedAfter {
                var inDocument = document["order"]!
                for (field, value) in changes { inDocument = changing(inDocument, field, value) }
                document = changing(document, "order", inDocument)
            }
            var package = CocPackage(document: try CocDocument(json: document), config: nil)
            package.state.status = .finalized
            package.state.contactId = contact
            let fake = FakeQBench(order)
            let attempt = try await send(&package, fake).attempt
            let writes = fake.writes
            _ = try await send(&package, fake)
            XCTAssertEqual(fake.writes, writes, "not sent again")
            return (attempt, fake)
        }
        let pat = try await sent("5")
        XCTAssertEqual(pat.fake.bodies("update_order"), [.object(["contact_email": .string("pat@example.com"),
                                                                  "contact_phone": .string("555-0101")])])
        for none in [nil, ""] {
            let nobody = try await sent(none)
            XCTAssertEqual(nobody.fake.writes, 0)
            XCTAssertEqual(nobody.attempt.result, .sent)
        }
        let changed = try await sent("6", order: ["contact_email": .string("desk@example.com")])
        XCTAssertEqual(changed.attempt.result, .sentWithConflicts)
        XCTAssertEqual(changed.fake.order["contact_email"]?.text, "desk@example.com")
        XCTAssertEqual(changed.fake.order["contact_phone"]?.text, "555-0102", "the phone is still sent")
        let replaced = try await sent("6", order: ["contact_email": .string("pat@example.com")], downloadedAfter: true)
        XCTAssertEqual(replaced.attempt.result, .sent)
        XCTAssertEqual(replaced.fake.order["contact_email"]?.text, "lee@example.com")
    }

    func testNYNewSampleNeedsAPackageId() async throws {
        var package = try Golden.package("ny-filled")
        package.state.newSamples[0].fields.set("package_id", to: "")
        let attempt = try await send(&package, FakeQBench(order("ny-filled"))).attempt
        XCTAssert(attempt.result == .refused && attempt.problems[0].contains("package_id is required"))
    }

    // MARK: saving

    func testProgressIsOnDiskWhenInterrupted() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("coc-push-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try PackageStore(folder: folder), package = try Golden.package("ma-filled")
        let fake = try FakeQBench(order(), failing: [5: .down])
        _ = await Pusher.push(package, client: fake, save: store.save)
        let onDisk = try store.load(package.packageId)
        XCTAssertEqual(onDisk.sync.status, .partial)
        XCTAssertEqual(onDisk.sync.newSampleIds["local-1"], "200001")
        _ = await Pusher.push(onDisk, client: fake, save: store.save)
        XCTAssertEqual(try store.load(package.packageId).sync.status, .sent)
    }

    /// When progress can't be saved the send stops, says so, and sending again still finishes it.
    func testStopsWhenItCantSave() async throws {
        struct Full: LocalizedError { var errorDescription: String? { "disk full" } }
        let package = try Golden.package("ma-filled"), fake = try FakeQBench(order())
        let nothing = await Pusher.push(package, client: fake, save: { _ in throw Full() })
        XCTAssertEqual(nothing.attempt.result, .interrupted)
        XCTAssertEqual(fake.writes, 0, "not even started")
        XCTAssertNotNil(nothing.saveError)

        let halfway = await Pusher.push(package, client: fake, save: { if !$0.sync.newSampleIds.isEmpty { throw Full() } })
        XCTAssertEqual(halfway.attempt.error, "The COC could not be saved: disk full")
        XCTAssertEqual(fake.writes, 3)
        var restarted = package
        let again = try await send(&restarted, fake).attempt
        XCTAssertEqual(again.result, .sent)
        XCTAssertEqual(fake.count("create_sample"), 1)
    }

    // MARK: values

    func testWritebackValues() {
        let cases: [(String?, WritebackType, JSONValue)] = [
            (" a ", .text, .string("a")), ("", .text, .null), (nil, .number, .null), ("4.50", .number, .string("4.50")),
            ("Yes", .bool, .bool(true)), ("x", .bool, .bool(true)), ("no", .bool, .bool(false)), (nil, .bool, .bool(false)),
            ("Ethanol, Butane,, ", .list, .array([.string("Ethanol"), .string("Butane")])), (nil, .list, .array([])),
            (" 12 ", .integer, .int(12)), ("", .integer, .null),
        ]
        for (value, type, expected) in cases { XCTAssertEqual(WritebackValue.toAPI(value, type), expected, "\(value ?? "nil") \(type)") }
        for number in ["", " ", "4", "4.5", ".5", "5.", "-1", "+1", "1e-3", " 7 "] { XCTAssert(WritebackValue.isNumber(number), number) }
        let templates: [(String, String?)] = [("{a}", "1"), ("{a} - {b}!", "1 - !"), ("{{a}}", "{a}"), ("", ""), ("{a", nil), ("a}", nil), ("{}", nil)]
        for (template, expected) in templates { XCTAssertEqual(WritebackValue.fill(template) { $0 == "a" ? "1" : "" }, expected, template) }
    }
}
