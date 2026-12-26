import XCTest
@testable import CocCore

final class SealsTests: XCTestCase {
    let everyone = ["client", "agent1", "verifier1"]

    /// The hash is from shasum, on text written by hand; tools/test_coc_hash.py has the same one.
    func testFixedExample() throws {
        let value = try JSONValue(text: #"{"\ud83d\ude00": {"y": [], "x": -2}, "\uffee": "", "a": "\u00e9\u2028\u007f\/\"\\\n\u0001\u001f", "B": [1, 1.0, null, true, {}]}"#)
        XCTAssertEqual(value.sha256, "224fe45016b71002df77596b2e8e5ba15821b6426af18905db785fb8b8e7e024")
    }

    /// The hashes in the golden packages are from tools/coc_hash.py.
    func testSameHashesAsPython() throws {
        var signatures = 0, finalized = 0
        for name in try Golden.cases("push") {
            let package = try Golden.package(name)
            XCTAssertEqual(package.brokenSignatures, [], name)
            XCTAssertFalse(package.wasChangedAfterFinalizing, name)
            signatures += package.state.signatures.count
            if package.state.status == .finalized {
                finalized += 1
                XCTAssertEqual(package.state.documentHash, package.currentDocumentHash, name)
            }
        }
        XCTAssertGreaterThan(signatures, 10)
        XCTAssertGreaterThan(finalized, 5)
    }

    func testWhichEditsBreakWhichSignature() throws {
        let package = try Golden.package("ma-filled")
        let form = try XCTUnwrap(package.config?.form), columns = try XCTUnwrap(package.config?.assayColumns)
        func field(_ id: String) -> FormField { form.sections.flatMap(\.fields).first { $0.id == id }! }
        func expect(_ roles: [String], _ what: String, line: UInt = #line, _ change: (inout CocPackage) -> Void) {
            var changed = package
            change(&changed)
            XCTAssertEqual(changed.brokenSignatures, roles, what, line: line)
            XCTAssert(changed.wasChangedAfterFinalizing, what, line: line)
        }
        expect(["client"], "order field") { $0.set(field("special_instructions"), to: "Rush") }
        expect(["client"], "contact") { $0.state.contactId = nil }
        expect(["agent1"], "transportation") { $0.set(field("vehicle_make"), to: "Dodge") }
        expect(["agent1"], "their own name") { $0.set(field("agent1_name"), to: "Other") }
        expect([], "the other agent's name") { $0.set(field("agent2_name"), to: "Pat Driver") }
        expect([], "the other verifier's name") { $0.set(field("verifier2_name"), to: "Pat Lab") }
        expect([], "arrival time stays open") { $0.set(field("arrival_time"), to: "10:00") }
        expect([], "intake notes stay open") { $0.set(field("sample_intake_notes"), to: "Cold") }
        expect(["verifier1"], "receiving") { $0.set(field("balance_serial"), to: "B-1") }
        expect(["client"], "sample field") { $0.set("net_weight_g", of: .downloaded("9003"), to: "9") }
        expect(["client"], "tick") { $0.setTicked(true, columns[0], of: .downloaded("9003")) }
        expect(["client"], "new sample") { $0.addSample() }
        expect(["client"], "new sample removed") { $0.removeSample(.new("local-1")) }
        expect([], "audit") { $0.state.audit.removeLast() }

        var sent = package
        sent.sync.status = .sent
        XCTAssertFalse(sent.wasChangedAfterFinalizing, "Send adds to the package")
        // put back by hand to what was downloaded: the same as never edited
        var restored = package
        restored.set("net_weight_g", of: .downloaded("9003"), to: "9")
        restored.set("net_weight_g", of: .downloaded("9003"), to: package.value("net_weight_g", of: .downloaded("9003")))
        XCTAssertEqual(restored.brokenSignatures, [])
    }

    /// Without signed_by the lab's fields are the verifiers', and the other sample fields the client's.
    func testLabFieldsWithoutSignedBy() throws {
        var package = try Golden.package("ny-filled")
        package.state.signatures["verifier2"] = package.signature(by: .verifier2, name: "Lab Person", imagePNG: "data:")
        XCTAssertEqual(package.brokenSignatures, [])
        package.set("lab_weight_g", of: .downloaded("199"), to: "3")
        XCTAssertEqual(package.brokenSignatures, ["verifier2"])
        package.set("lab_weight_g", of: .downloaded("199"), to: nil)
        package.addSample()
        XCTAssertEqual(package.brokenSignatures, ["client"], "nothing of the lab's in it yet")
    }

    func testSignaturesOnTheForm() throws {
        let ma = try XCTUnwrap(Golden.package("ma-filled").config)
        let transport = try XCTUnwrap(ma.form.sections.first { $0.id == "transport" })
        XCTAssertEqual(ma.signatures(in: transport).map(\.label), ["Agent #1", "Agent #2"])
        XCTAssertEqual(ma.signatures(in: nil), [])
        // a config from before signatures had names
        guard var old = ma.json.object, var form = old["form"]?.object else { return XCTFail() }
        form["signatures"] = nil
        old["form"] = .object(form)
        let config = try LocationConfig(json: .object(old))
        XCTAssertEqual(config.signatures.map(\.role), [.client, .agent1, .verifier1])
        XCTAssertEqual(config.signatures(in: nil).count, 3)
        XCTAssertEqual(config.signatures(in: transport), [])
    }

    func testSignEditAndVoid() throws {
        let golden = try Golden.package("ma-filled"), config = try XCTUnwrap(golden.config)
        var package = CocPackage(document: golden.document, config: config)
        func field(_ id: String) -> FormField { config.form.sections.flatMap(\.fields).first { $0.id == id }! }
        package.sign(.agent1, name: " Sam Driver ", imagePNG: "data:")
        XCTAssertEqual(package.value(field("agent1_name")), "Sam Driver", "fills in the name")
        package.sign(.agent2, name: "Pat Driver", imagePNG: "data:")
        package.sign(.client, name: "Pat Example", imagePNG: "data:")
        XCTAssertEqual(package.brokenSignatures, [], "signing later doesn't touch the ones before")
        XCTAssertEqual(package.state.audit.map(\.action), [.fieldChanged, .signed, .fieldChanged, .signed, .fieldChanged, .signed])
        XCTAssertEqual(package.state.audit[1].target, "agent1")
        XCTAssertEqual(package.state.audit[1].to, .string("Sam Driver"))

        var edited = package
        edited.set(field("arrival_time"), to: "10:00")
        XCTAssertEqual(package.signaturesVoided(by: edited), [])
        edited.set(field("vehicle_make"), to: "Dodge")
        XCTAssertEqual(package.signaturesVoided(by: edited), [.agent1, .agent2])
        edited.addSample()
        XCTAssertEqual(package.signaturesVoided(by: edited), [.client, .agent1, .agent2])
        edited.void([.agent1, .verifier1])
        XCTAssertEqual(edited.state.signatures.keys, ["agent2", "client"])
        XCTAssertEqual(edited.state.audit.last?.action, .signatureVoided)
        XCTAssertEqual(edited.state.audit.last?.from, .string("Sam Driver"))
    }

    func testSigning() throws {
        var package = try Golden.package("ma-refused-draft")
        let date = Date(timeIntervalSince1970: 1_798_000_000), zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let signature = try XCTUnwrap(package.signature(by: .agent2, name: "Pat Example", imagePNG: "data:", at: date, in: zone))
        XCTAssertEqual(signature.signedAt, timestamp(date))
        XCTAssertEqual(signature.tzOffsetMin, 300, "as JavaScript's: positive west of Greenwich")
        package.state.signatures["agent2"] = signature
        XCTAssertEqual(try CocPackage(json: JSONValue(data: package.json.data(pretty: true))).brokenSignatures, [], "after saving")
        package.state.signatures["agent1"] = signature
        XCTAssertEqual(package.brokenSignatures, ["agent1"], "a signature doesn't fit another role")
        XCTAssertNil(CocPackage(document: package.document, config: nil).signature(by: .client, name: "", imagePNG: ""))
    }
}
