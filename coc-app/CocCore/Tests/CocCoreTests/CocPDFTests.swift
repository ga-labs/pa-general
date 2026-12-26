import PDFKit
import XCTest
@testable import CocCore

final class CocPDFTests: XCTestCase {
    func pages(_ package: CocPackage) throws -> [String] {
        let pdf = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(package.pdf)))
        return (0..<pdf.pageCount).map { (pdf.page(at: $0)?.string ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    }

    func field(_ id: String, _ package: CocPackage) -> FormField { package.config!.form.sections.flatMap(\.fields).first { $0.id == id }! }

    /// The PDF outlives the COC on the iPad, so whatever was filled in must be on it.
    func testEverythingIsOnIt() throws {
        for name in ["ny-filled", "ma-filled"] {
            var package = try Golden.package(name)
            let config = try XCTUnwrap(package.config)
            var expected: [String] = []
            for (index, field) in config.form.sections.flatMap(\.fields).enumerated() where !field.readonly {
                if [.text, .number, .choice].contains(field.type) {
                    package.set(field, to: "V\(index)x")
                    expected.append("V\(index)x")
                }
            }
            for id in package.sampleIDs {
                for (index, field) in config.form.sampleFields.enumerated() where field.type == .text {
                    package.set(field.id, of: id, to: "s\(index)")
                    expected.append("s\(index)")
                }
            }
            let text = try pages(package).joined(separator: " ")
            for value in expected { XCTAssert(text.contains(value), "\(name): \(value)") }
            XCTAssert(text.contains("Order \(package.document.order.displayId ?? package.document.order.id)"))
            XCTAssert(text.contains(try XCTUnwrap(package.state.documentHash)))
            XCTAssert(text.contains("terms and conditions as specified"))
            for column in config.assayColumns { XCTAssert(text.contains(column.label), column.label) }
        }
    }

    /// What the layout in the config doesn't mention is printed after it.
    func testNothingIsLostByTheLayout() throws {
        let golden = try Golden.package("ny-filled")
        guard var json = golden.config?.json.object, var form = json["form"]?.object else { return XCTFail() }
        form["print"] = try JSONValue(text: #"{"sections": [{"label": "Only This", "rows": [[{"field": "gps_id"}]]}]}"#)
        json["form"] = .object(form)
        var package = CocPackage(document: golden.document, config: try LocationConfig(json: .object(json)))
        package.set(field("scale_serial", package), to: "SC-77")
        package.sign(.client, name: "Gail Grower", imagePNG: "data:")
        let text = try pages(package).joined(separator: " ")
        for part in ["Only This: GPS ID:", "Other Details:", "SC-77", "Gail Grower", "Point of Contact Signature: Signed", "Not finalized"] {
            XCTAssert(text.contains(part), part)
        }
    }

    func testLongOnes() throws {
        var package = try Golden.package("ny-filled")
        package.set(field("special_instructions", package), to: (1...900).map { "word\($0)" }.joined(separator: " ") + "\n\nend.")
        for index in 1...60 { package.set("sample_name", of: package.addSample(), to: "Strain \(index)") }
        package.set("sample_name", of: package.sampleIDs[1], to: (1...700).map { "long\($0)" }.joined(separator: " "))
        let pages = try pages(package), text = pages.joined(separator: " ")
        for part in (1...900).map({ "word\($0)" }) + (1...700).map({ "long\($0)" }) + (1...60).map({ "Strain \($0)" }) + ["end."] {
            XCTAssert(text.contains(part), part)
        }
        for (index, page) in pages.enumerated() { XCTAssert(page.contains("Page \(index + 1) of \(pages.count)")) }
        XCTAssertLessThan(pages.count, 16)
    }

    func testChangeHistory() throws {
        let golden = try Golden.package("ny-filled"), config = try XCTUnwrap(golden.config)
        var package = CocPackage(document: golden.document, config: config)
        func edit(_ change: (inout CocPackage) -> Void) {
            let old = package
            change(&package)
            package.recordChanges(since: old)
        }
        var added = SampleID.new("")
        package.sign(.client, name: "Gail Grower", imagePNG: "data:")
        package.void([.client])
        edit { $0.set(field("gp_arrival_time", $0), to: "15:05") }
        edit { $0.set("lab_weight_g", of: .downloaded("199"), to: "3.5") }
        edit { added = $0.addSample() }
        edit { $0.set("sample_name", of: added, to: "Kush") }
        edit { $0.setTicked(true, config.assayColumns[1], of: added) }
        edit { $0.setTicked(false, config.assayColumns[1], of: added) }
        edit { $0.state.contactId = $0.document.order.customer.contacts[0].id }
        let last = try XCTUnwrap(try pages(package).last)
        for part in ["Change History", "Point of Contact Signature Signed by Gail Grower Removed", "Time of Arrival at G/P 3:05 PM",
                     "Lab Weight (g) 3.5", "Sample 3 (Kush) Added", "Sample 3 (Kush): Strain Name Kush", "Terpenes Ticked Not ticked",
                     "Point of Contact Pat Example"] {
            XCTAssert(last.contains(part), "\(part) in \(last)")
        }
        edit { $0.removeSample(added) }
        package.set(field("special_instructions", package), to: (1...2000).map { "w\($0)" }.joined(separator: " "))
        let old = CocPackage(document: golden.document, config: config)
        package.recordChanges(since: old)
        let text = try pages(package).joined(separator: " ")
        XCTAssert(text.contains("A sample that was removed"))
        XCTAssertEqual(text.components(separatedBy: "w2000").count, 3, "whole, in the notes and in the history")
        XCTAssertFalse(try pages(CocPackage(document: golden.document, config: config)).joined().contains("Change History"))
    }

    func testTimesAreTheSignersOwn() throws {
        var package = try Golden.package("ny-filled")
        package.state.status = .draft
        package.set(field("gp_arrival_time", package), to: "15:05")
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York")), date = try XCTUnwrap(date(timestamp: "2026-12-26T02:30:00+00:00"))
        package.state.signatures = [:]
        for role in [SignatureRole.client, .agent1, .verifier1] { package.sign(role, name: "Pat Example", imagePNG: "data:", at: date, in: zone) }
        XCTAssert(package.finalize(at: date.addingTimeInterval(60)))
        let text = try pages(package).joined(separator: " ")
        XCTAssert(text.contains("3:05 PM"))
        XCTAssert(text.contains("Signed 12/25/2026 9:30 PM"), text)
        XCTAssert(text.contains("Finalized 12/25/2026 9:31 PM"))
        XCTAssertEqual(package.pdfName, "COC \(package.document.order.displayId ?? package.document.order.id) 2026-12-25 213100.pdf")
        XCTAssertEqual(package.exportName, "coc-\(package.document.order.displayId ?? package.document.order.id)-20261225-213100.package.json")
        XCTAssertNil(CocPackage(document: package.document, config: nil).pdf)
    }
}
