import XCTest
@testable import CocCore

final class DocumentBuilderTests: XCTestCase {
    func config(_ name: String) throws -> LocationConfig { try LocationConfig(json: Golden.json("config/\(name).json")) }

    /// Every golden build case: the same document as coc_build.py, byte for byte, and the same warnings.
    func testSameDocumentsAsPython() throws {
        for name in try Golden.cases("build") {
            let folder = "build/\(name)"
            func input(_ file: String) throws -> JSONValue? {
                let path = "\(folder)/\(file).json"
                return try Golden.allFiles().contains(path) ? Golden.json(path) : nil
            }
            let expected = try Golden.json("\(folder)/expected.json")
            let golden = try CocDocument(json: Golden.json("\(folder)/document.json"))
            let (document, warnings) = try DocumentBuilder.build(
                order: Golden.json("\(folder)/order.json"), customer: input("customer"),
                contacts: input("contacts")?.array ?? [], config: config(XCTUnwrap(expected["config"]?.string)),
                generatedAt: XCTUnwrap(golden.generatedAt))
            XCTAssertEqual(warnings, expected["warnings"]?.array?.compactMap(\.string), name)
            XCTAssertEqual(document.source["builder"], .string("CocCore"))
            var json = try XCTUnwrap(document.json.object)  // the builder's name is the only difference
            var source = document.source
            source["builder"] = golden.source["builder"]
            json["source"] = .object(source)
            try assertSameFile(.object(json), "\(folder)/document.json")
        }
    }

    func testAssayInTwoColumnsIsReportedAndTheFirstWins() throws {
        var json = try XCTUnwrap(Golden.json("config/ma.json").object)
        var columns = try XCTUnwrap(json["assay_columns"]?.array)
        var terpenes = try XCTUnwrap(columns[1].object)
        terpenes["assay_ids"] = .array([.int(2), .string("1")])  // 1 is Potency's; text and number ids match
        columns[1] = .object(terpenes)
        json["assay_columns"] = .array(columns)
        let order = try JSONValue(text: #"{"id": 1, "samples": [{"id": 2, "tests": [{"assay_id": 1}]}]}"#)
        let (document, warnings) = try DocumentBuilder.build(order: order, customer: .object([:]), contacts: [],
                                                             config: LocationConfig(json: .object(json)))
        XCTAssertEqual(warnings, ["config: assay 1 is in both 'Potency' and 'Terpenes'",
                                  "no customer record: company name, CCC number and address will be empty"])
        XCTAssertEqual(document.samples[0].requestedColumns, ["Potency"])
    }

    func testUnusableOrdersAreRefused() throws {
        let ma = try config("ma")
        for (text, place) in [("{}", "order.id"), ("[]", "order.id"), (#"{"id": 1, "samples": {}}"#, "order.samples"),
                              (#"{"id": 1, "samples": [{"id": 2}, {}]}"#, "order.samples[1].id")] {
            XCTAssertThrowsError(try DocumentBuilder.build(order: JSONValue(text: text), customer: nil, contacts: [], config: ma)) {
                XCTAssertEqual(($0 as? ModelError)?.path, place)
            }
        }
    }
}
