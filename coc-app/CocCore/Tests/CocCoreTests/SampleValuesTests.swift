import XCTest
@testable import CocCore

final class SampleValuesTests: XCTestCase {
    /// The golden MA order, just downloaded. Sample 9002 has pesticides, and one of the six microbial tests.
    func fresh(_ name: String = "ma-filled") throws -> CocPackage {
        let golden = try Golden.package(name)
        return CocPackage(document: golden.document, config: golden.config)
    }

    func column(_ key: String, _ package: CocPackage) throws -> AssayColumn {
        try XCTUnwrap(package.config?.assayColumns.first { $0.key == key })
    }

    let first = SampleID.downloaded("9001"), second = SampleID.downloaded("9002")

    func plan(_ package: CocPackage) async throws -> [String] {
        var package = package
        package.state.status = .finalized
        let fake = FakeQBench(try Golden.json("push/ma-filled/order.json"))
        let attempt = await Pusher.push(package, client: fake, dryRun: true, save: { _ in }).attempt
        XCTAssertEqual(attempt.problems, [])
        return attempt.planned
    }

    func testFields() throws {
        var package = try fresh()
        XCTAssertEqual(package.value("net_weight_g", of: first), "4.3")
        package.set("net_weight_g", of: first, to: "4.5")
        XCTAssertEqual(package.value("net_weight_g", of: first), "4.5")
        package.set("net_weight_g", of: first, to: "")
        XCTAssertNil(package.value("net_weight_g", of: first), "cleared")
        XCTAssertEqual(package.state.samples.keys, ["9001"])
        package.set("net_weight_g", of: first, to: "4.3")
        XCTAssertEqual(package.state, try fresh().state, "put back is not edited")
    }

    func testTicks() throws {
        var package = try fresh()
        let potency = try column("Potency", package), metals = try column("Heavy Metals", package)
        XCTAssertEqual(package.tick(potency, of: first), .empty)
        package.setTicked(true, metals, of: first)
        package.setTicked(true, potency, of: first)
        XCTAssertEqual(package.tick(potency, of: first), .ticked)
        XCTAssertEqual(package.state.samples["9001"]?.requestedColumns, ["Potency", "Heavy Metals"], "in the form's order")
        for column in [potency, metals] { package.setTicked(false, column, of: first) }
        XCTAssertEqual(package.state, try fresh().state)
    }

    func testColumnsInQBench() throws {
        var package = try fresh()
        let pesticides = try column("Pesticides", package), microbials = try column("Microbials", package)
        XCTAssertEqual(package.tick(pesticides, of: second), .inQBench)
        package.setTicked(false, pesticides, of: second)
        XCTAssertEqual(package.state, try fresh().state, "can't be unticked")

        XCTAssertEqual(package.tick(microbials, of: second), .partly(ticked: false))
        XCTAssertEqual(package.tests(microbials, of: second), ["SAL"])
        package.setTicked(true, microbials, of: second)
        XCTAssertEqual(package.tick(microbials, of: second), .partly(ticked: true))
        package.setTicked(false, microbials, of: second)
        XCTAssertEqual(package.state, try fresh().state)
    }

    /// Send creates what is missing from every listed column, so a partly tested one is only listed when it was ticked.
    func testEditingAFieldAddsNoTests() async throws {
        var package = try fresh()
        package.set("net_weight_g", of: second, to: "4.5")
        var planned = try await plan(package)
        XCTAssertEqual(planned, ["update sample 9002: net_weight_g"])

        package.setTicked(true, try column("Potency", package), of: second)
        planned = try await plan(package)
        XCTAssertEqual(planned.filter { $0.contains("create test") }.count, 1, "\(planned)")

        package.setTicked(true, try column("Microbials", package), of: second)
        planned = try await plan(package)
        XCTAssertEqual(planned.filter { $0.contains("(Microbials)") }.count, 5, "the rest of the six")
    }

    func testTickingForAll() throws {
        var package = try fresh()
        let microbials = try column("Microbials", package), new = package.addSample()
        package.setTickedForAll(true, microbials)
        XCTAssertEqual(package.sampleIDs.map { package.tick(microbials, of: $0) }, [.ticked, .partly(ticked: false), .ticked, .ticked])
        package.setTicked(true, microbials, of: second)
        package.setTickedForAll(false, microbials)
        package.removeSample(new)
        XCTAssertEqual(package.state, try fresh().state)
    }

    func testNewSample() async throws {
        var package = try fresh()
        let new = package.addSample()
        XCTAssert(package.isBlank(new))
        XCTAssertEqual(package.sampleIDs.last, new)
        XCTAssertEqual(package.problems(of: new).keys, ["metrc_sample_id", "metrc_sample_type", "sample_name"])
        XCTAssertEqual(package.problems(of: first).keys, [])

        package.set("metrc_sample_type", of: new, to: "Edible")
        package.set("sample_name", of: new, to: " Gummies ")
        package.set("metrc_sample_id", of: new, to: "1A4000000000000000009001")
        XCTAssertEqual(package.name(of: new), "Gummies")
        XCTAssertEqual(package.problems(of: new)["metrc_sample_id"], .taken(by: "Example Item 9001"))
        // also when that one was given another tag here: QBench still has the old one when Send looks
        package.set("metrc_sample_id", of: first, to: "1A4000000000000000009999")
        XCTAssertNotNil(package.problems(of: new)["metrc_sample_id"])
        package.set("metrc_sample_id", of: first, to: "1A4000000000000000009001")

        package.set("metrc_sample_id", of: new, to: "1A4000000000000000009901")
        package.set("net_weight_g", of: new, to: "two")
        XCTAssertEqual(package.problems(of: new).keys, ["net_weight_g"])
        package.set("net_weight_g", of: new, to: "2")
        XCTAssertEqual(package.problems(of: new).keys, [])
        XCTAssertFalse(package.isBlank(new))

        let twin = package.addSample()
        package.set("metrc_sample_id", of: twin, to: " 1A4000000000000000009901")
        XCTAssertEqual(package.problems(of: twin)["metrc_sample_id"], .taken(by: "Gummies"))
        package.removeSample(twin)

        package.setTicked(true, try column("Potency", package), of: new)
        let planned = try await plan(package)
        XCTAssertEqual(planned.count, 2, "\(planned)")
        XCTAssert(package.canRemove(new))
        XCTAssertFalse(package.canRemove(first))
        guard case .new(let id) = new else { return XCTFail() }
        package.sync.newSampleIds[id] = "9100"
        package.removeSample(new)
        XCTAssertEqual(package.sampleIDs.count, 4, "already in QBench")
    }

    func testNames() throws {
        let ny = try fresh("ny-filled"), ma = try fresh()
        XCTAssertEqual(ma.name(of: first), "Example Item 9001")
        XCTAssertEqual(ma.ids(of: first), "TST9001 · 1A4000000000000000009001")
        XCTAssertEqual(ny.ids(of: .downloaded("198")), "198 · PKG-198")
    }
}
