import XCTest
@testable import CocCore

final class ModelTests: XCTestCase {
    // MARK: nothing is lost

    func testConfigsDocumentsAndPackagesComeBackByteForByte() throws {
        for name in ["ma", "ny-sandbox"] {
            try assertSameFile(LocationConfig(json: Golden.json("config/\(name).json")).json, "config/\(name).json")
        }
        let builds = try Golden.cases("build"), pushes = try Golden.cases("push")
        XCTAssert(builds.count >= 7 && pushes.count >= 11)
        for name in builds {
            let path = "build/\(name)/document.json"
            try assertSameFile(CocDocument(json: Golden.json(path)).json, path)
        }
        for name in pushes { try assertSameFile(Golden.package(name).json, "push/\(name)/package.json") }
    }

    /// Edits every part of a package saved by a newer app. Only what was edited may change.
    func testEditingKeepsUnknownKeys() throws {
        var package = try Golden.package("ny-newer-app")
        let before = package.json
        package.state.status = .draft
        package.state.contactId = nil
        package.state.finalizedAt = nil
        package.state.fields.set("email_to", to: nil)
        package.state.samples["198"]?.fields.set("lab_initials", to: "XY")
        package.state.samples["198"]?.requestedColumns.append("Terpenes")
        package.state.samples["199"] = nil
        package.state.newSamples[0].fields.set("batch_id", to: "B-9")
        package.state.audit.append(AuditEntry(at: "2026-12-24T17:00:00+00:00", .contactChosen, from: .string("1"), to: .null))
        package.sync.status = .sent
        package.sync.lastSentAt = "2026-12-24T18:00:00+00:00"
        package.sync.newSampleIds["n1"] = "200001"
        package.sync.attempts.append(["result": .string("sent")])

        XCTAssertEqual(differences(before, package.json), [
            "state.status", "state.contact_id", "state.fields.email_to", "state.samples.198.fields.lab_initials",
            "state.samples.198.requested_columns[2]", "state.samples.199", "state.new_samples[0].fields.batch_id",
            "state.audit[1]", "state.finalized_at", "sync.status", "sync.new_sample_ids.n1", "sync.attempts[0]",
            "sync.last_sent_at",
        ])
        XCTAssertEqual(package.json["state"]?["contact_id"], .null, "cleared, not dropped")
        XCTAssertEqual(try CocPackage(data: package.json.data(pretty: true)), package)
    }

    func testAbsentStaysAbsent() throws {
        let entry = try SampleEntry(json: JSONValue(text: "{}"), path: "entry")
        XCTAssertEqual(entry.json, .object([:]))
        XCTAssertNil(try Golden.package("ma-filled").json["sync"]?["last_sent_at"])
    }

    /// Paths where two values differ.
    func differences(_ a: JSONValue?, _ b: JSONValue?, _ path: String = "") -> [String] {
        if a == b { return [] }
        if let x = a?.object, let y = b?.object {
            let keys = x.keys + y.keys.filter { !x.contains($0) }
            return keys.flatMap { differences(x[$0], y[$0], path.isEmpty ? $0 : "\(path).\($0)") }
        }
        if let x = a?.array, let y = b?.array {
            return (0..<max(x.count, y.count)).flatMap {
                differences($0 < x.count ? x[$0] : nil, $0 < y.count ? y[$0] : nil, "\(path)[\($0)]")
            }
        }
        return [path]
    }

    // MARK: the typed properties

    func testPackageProperties() throws {
        let package = try Golden.package("ma-filled")
        let (document, state) = (package.document, package.state)
        XCTAssertEqual(package.packageId, "00000000-0000-4000-8000-000000000001")
        XCTAssertEqual(document.order.id, "4242")
        XCTAssertEqual(document.order.displayId, "TST4242")
        XCTAssertEqual(document.order["vehicle_make"], "Ford")
        XCTAssertNil(document.order["agent1_name"])
        XCTAssertEqual(document.order.customer.addressLines, ["1 Example Way", "Springfield, MA 01100"])
        XCTAssertEqual(document.order.customer.contacts.map(\.id), ["6", "5"])
        XCTAssertEqual(document.order.customer.contacts[1]["phone"], "555-0101")
        XCTAssertEqual(document.samples.map(\.id), ["9001", "9002", "9003"])
        XCTAssertEqual(document.samples[0]["gross_weight_g"], "5.0")
        XCTAssertEqual(document.samples[1].requestedColumns, ["Microbials", "Pesticides"])
        XCTAssertEqual(document.samples[1].tests.map(\.assayId), ["4", "16"])
        XCTAssertEqual(document.lab.requiredSignatures, [.client, .agent1, .verifier1])

        XCTAssertEqual(state.status, .finalized)
        XCTAssertEqual(state.contactId, "5")
        XCTAssertEqual(state.fields.fields.first, "agent1_name")
        XCTAssertEqual(state.samples.keys, ["9001", "9002"])
        XCTAssertEqual(state.samples["9001"]?.requestedColumns, ["Potency", "Microbials"])
        XCTAssertEqual(state.newSamples.map(\.localId), ["local-1"])
        XCTAssertEqual(state.signatures[SignatureRole.agent1.rawValue]?.name, "Sam Driver")
        XCTAssertEqual(state.signatures["client"]?.tzOffsetMin, 300)
        XCTAssertEqual(state.audit.map(\.action), [.opened, .fieldChanged, .columnTicked, .finalized])
        XCTAssertEqual(state.audit[1].from, .null, "recorded as empty")
        XCTAssertNil(state.audit[2].from, "not recorded")

        XCTAssertEqual(package.sync.status, .notSent)
        let resend = try Golden.package("ma-resend-after-drop").sync
        XCTAssertEqual(resend.status, .partial)
        XCTAssertEqual(resend.newSampleIds["local-1"], "100001")
        XCTAssertEqual(resend.attempts[0]["result"], .string("interrupted"))
        XCTAssertNil(try Golden.package("ma-nothing-edited").config)
    }

    func testClearedIsNotTheSameAsNotEdited() throws {
        var fields = try Golden.package("ma-cleared").state.fields
        XCTAssert(fields.isEdited("special_instructions") && fields["special_instructions"] == nil)
        XCTAssertFalse(fields.isEdited("agent1_name"))
        fields.undo("special_instructions")
        XCTAssertFalse(fields.isEdited("special_instructions"))
    }

    func testConfigProperties() throws {
        let ma = try LocationConfig(json: Golden.json("config/ma.json"))
        XCTAssertEqual(ma.configVersion, "20261224T000000Z")
        XCTAssertEqual(ma.orderFields["date_requested"], "date_cust_requested")
        XCTAssertEqual(ma.sampleFields["gross_weight_g"], "customer_sample_weight")
        XCTAssertEqual(ma.assayColumns.first { $0.key == "Microbials" }?.createAssayIds, ["16", "19", "20", "22", "24", "25"])
        XCTAssertEqual(ma.writeback.order["transported_by"]?.field, "client_pickup")
        XCTAssertEqual(ma.writeback.order["transported_by"]?.type, .text)
        XCTAssertEqual(ma.writeback.sample["extraction_solvent"]?.type, .list)
        XCTAssertEqual(ma.writeback.newSampleKey, "metrc_sample_id")
        XCTAssertEqual(ma.writeback.newSample["description"], "{sample_name}")
        XCTAssertEqual(ma.form.sections.map(\.id), ["client", "transport", "notes", "receiving"])
        XCTAssertEqual(ma.form.sections.map(\.labOnly), [false, false, false, true])
        XCTAssertEqual(ma.form.sections[1].fields[0].optionsFrom, "lab.transported_by_options")
        XCTAssertEqual(ma.form.sampleFields.filter(\.requiredForNew).map(\.id),
                       ["metrc_sample_id", "metrc_sample_type", "sample_name"])
        XCTAssertEqual(try LocationConfig(json: Golden.json("config/ny-sandbox.json")).writeback.contact["id"]?.type, .integer)
    }

    // MARK: new packages and bad files

    /// Same as coc_push.new_package, key for key.
    func testNewPackage() throws {
        let golden = try Golden.package("ma-nothing-edited")
        var package = CocPackage(document: golden.document, config: nil,
                                 id: UUID(uuidString: golden.packageId)!, createdAt: golden.createdAt)
        XCTAssertEqual(package.state.status, .draft)
        XCTAssertEqual(package.json["state"]?["document_hash"], .null)
        package.state.status = .finalized
        package.state.finalizedAt = golden.state.finalizedAt
        package.state.documentHash = golden.state.documentHash
        try assertSameFile(package.json, "push/ma-nothing-edited/package.json")

        let config = try LocationConfig(json: Golden.json("config/ma.json"))
        let withConfig = CocPackage(document: golden.document, config: config)
        XCTAssertEqual(try CocPackage(data: withConfig.json.data()).config, config)
        XCTAssertEqual(withConfig.packageId, withConfig.packageId.lowercased())
        XCTAssertEqual(timestamp(Date(timeIntervalSince1970: 0)), "1970-01-01T00:00:00+00:00")
    }

    func testPartsMadeInTheAppReadBack() throws {
        let made: [(any JSONModel, (JSONValue) throws -> any JSONModel)] = [
            (Signature(name: "Pat", imagePNG: "data:", signedAt: "now", tzOffsetMin: -60, sectionHash: "00"),
             { try Signature(json: $0, path: "x") }),
            (AuditEntry(at: "now", .fieldChanged, target: "a", from: .null, to: .string("b"), note: "n"),
             { try AuditEntry(json: $0, path: "x") }),
            (SampleEntry(fields: ["a": nil], requestedColumns: ["Potency"]), { try SampleEntry(json: $0, path: "x") }),
            (NewSample(fields: ["a": "1"]), { try NewSample(json: $0, path: "x") }),
        ]
        for (model, read) in made { XCTAssertEqual(try read(model.json).json, model.json) }
        XCTAssertEqual(SampleEntry(requestedColumns: []).json, .object(["fields": .object([:]), "requested_columns": .array([])]))
    }

    func testWrongFilesAreRefusedWithTheirPlace() throws {
        let good = try Golden.json("push/ma-filled/package.json")
        let wrong: [([String], JSONValue?, String)] = [
            (["kind"], .string("coc-document"), "package.kind"),
            (["schema_version"], .string("2.0"), "package.schema_version"),
            (["state"], nil, "package.state"),
            (["state", "audit"], nil, "package.state.audit"),
            (["state", "status"], .string("done"), "package.state.status"),
            (["state", "fields", "agent1_name"], .int(5), "package.state.fields.agent1_name"),
            (["state", "samples", "9001", "requested_columns"], .string("Potency"), "package.state.samples.9001.requested_columns"),
            (["document", "samples"], .array([.object([:])]), "package.document.samples[0].id"),
            (["document", "order", "customer"], .null, "package.document.order.customer"),
            (["config", "form"], nil, "package.config.form"),
            (["sync", "attempts"], .array([.int(1)]), "package.sync.attempts[0]"),
        ]
        for (keys, value, place) in wrong {
            XCTAssertThrowsError(try CocPackage(json: replacing(keys[...], in: good, with: value)), place) {
                XCTAssertEqual(($0 as? ModelError)?.path, place)
            }
        }
        XCTAssertThrowsError(try CocPackage(data: Data("{\"kind\": \"coc-pack".utf8)), "cut off")
    }

    func replacing(_ keys: ArraySlice<String>, in json: JSONValue, with value: JSONValue?) -> JSONValue {
        guard let key = keys.first, var object = json.object else { return value ?? .null }
        object[key] = keys.count == 1 ? value : replacing(keys.dropFirst(), in: object[key]!, with: value)
        return .object(object)
    }
}
