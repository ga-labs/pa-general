import XCTest
@testable import CocCore

final class AuditTests: XCTestCase {
    var package: CocPackage!
    var now = Date(timeIntervalSince1970: 1_798_128_000)

    override func setUpWithError() throws {
        let golden = try Golden.package("ma-filled")
        package = CocPackage(document: golden.document, config: golden.config)
    }

    /// One edit, `seconds` after the one before.
    func edit(after seconds: TimeInterval = 1, _ change: (inout CocPackage) throws -> Void) rethrows {
        let old = package!
        now += seconds
        try change(&package)
        package.recordChanges(since: old, at: now)
    }

    /// "action target note: from > to"
    var audit: [String] {
        package.state.audit.map { entry in
            func text(_ json: JSONValue?) -> String { json.map { String(decoding: $0.data(), as: UTF8.self) } ?? "" }
            return [entry.action.rawValue, entry.target ?? "", entry.note ?? "", text(entry.from), text(entry.to)].joined(separator: "|")
        }
    }

    func field(_ id: String) throws -> FormField {
        try XCTUnwrap(package.config?.form.sections.flatMap(\.fields).first { $0.id == id })
    }

    func testTypingIsOneChange() throws {
        let make = try field("vehicle_make"), model = try field("vehicle_model")
        for text in ["For", "Fo", "F", "", "K", "Ki", "Kia"] { edit { $0.set(make, to: text) } }
        XCTAssertEqual(audit, [#"field_changed|vehicle_make||"Ford"|"Kia""#])
        XCTAssertEqual(package.state.audit[0].at, timestamp(now), "when it was finished")

        edit { $0.set(model, to: "N") }
        edit { $0.set(model, to: "") }
        XCTAssertEqual(audit.count, 1, "typed and taken back")

        edit(after: 3600) { $0.set(make, to: "Ram") }
        edit { $0.set(model, to: "R") }
        edit { $0.set(make, to: "Ford") }
        XCTAssertEqual(audit.dropFirst(), [#"field_changed|vehicle_make||"Kia"|"Ram""#, #"field_changed|vehicle_model||null|"R""#,
                                           #"field_changed|vehicle_make||"Ram"|"Ford""#])
    }

    func testContact() {
        edit { $0.state.contactId = "5" }
        edit { $0.state.contactId = nil }
        XCTAssertEqual(audit, [#"contact_chosen|||null|"5""#, #"contact_chosen|||"5"|null"#])
    }

    func testSamples() throws {
        let first = SampleID.downloaded("9001"), columns = try XCTUnwrap(package.config?.assayColumns)
        for text in ["4", "4.5"] { edit { $0.set("net_weight_g", of: first, to: text) } }
        edit { $0.set("gross_weight_g", of: first, to: "6") }
        edit { $0.setTicked(true, columns[0], of: first) }
        edit { $0.setTicked(false, columns[0], of: first) }
        XCTAssertEqual(audit, [#"field_changed|9001|net_weight_g|"4.3"|"4.5""#, #"field_changed|9001|gross_weight_g|"5.0"|"6""#,
                               #"column_ticked|9001|Potency||["Potency"]"#, "column_unticked|9001|Potency||[]"])
        edit(after: 100) { $0.set("net_weight_g", of: first, to: "4.3") }
        XCTAssertEqual(audit.last, #"field_changed|9001|net_weight_g|"4.5"|"4.3""#, "also when it's put back")

        package.state.audit = []
        edit { $0.setTickedForAll(true, columns[0]) }
        XCTAssertEqual(package.state.audit.map(\.target), ["9001", "9002", "9003"])
    }

    func testNewSamples() throws {
        var new = SampleID.new("")
        edit { new = $0.addSample() }
        XCTAssertEqual(package.state.audit.map(\.action), [.sampleAdded])
        edit { $0.removeSample(new) }
        XCTAssertEqual(audit, [], "added by accident")

        edit { new = $0.addSample() }
        edit { $0.set("sample_name", of: new, to: "Gummies") }
        edit { $0.removeSample(new) }
        XCTAssertEqual(package.state.audit.map(\.action), [.sampleAdded, .fieldChanged, .sampleRemoved])
        XCTAssertEqual(package.state.audit.last?.from, .string("Gummies"))
    }

    func testNothingChanged() {
        edit { _ in }
        XCTAssertEqual(audit, [])
    }
}
