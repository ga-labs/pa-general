import XCTest
@testable import CocCore

final class FormValuesTests: XCTestCase {
    func field(_ id: String, in package: CocPackage) throws -> FormField {
        try XCTUnwrap(package.config?.form.sections.flatMap(\.fields).first { $0.id == id })
    }

    func testEditing() throws {
        let golden = try Golden.package("ma-filled")
        var package = CocPackage(document: golden.document, config: golden.config)
        let make = try field("vehicle_make", in: package), agent = try field("agent1_name", in: package)
        let time = try field("departure_time", in: package)
        XCTAssertEqual(package.value(make), "Ford", "prefilled")
        XCTAssertNil(package.value(agent))

        package.set(make, to: "Ford ")
        XCTAssertEqual(package.value(make), "Ford ", "a space while typing is kept")
        package.set(make, to: "")
        XCTAssertNil(package.value(make), "cleared, not back to the downloaded value")
        XCTAssert(package.state.fields.isEdited("vehicle_make"))
        package.set(make, to: "Ford")
        XCTAssertFalse(package.state.fields.isEdited("vehicle_make"), "put back")

        package.set(agent, to: "Sam")
        package.set(time, to: "09:15")
        XCTAssertEqual(package.state.fields.fields, ["agent1_name", "departure_time"])
        for field in [agent, time] { package.set(field, to: "") }
        XCTAssert(package.state.fields.isEmpty)
    }

    /// Edited fields go by the field's id, the downloaded value by its source.
    func testFieldWithAnotherSource() throws {
        var order = try XCTUnwrap(Golden.json("push/ma-filled/package.json")["document"]?.object)
        var fields = try XCTUnwrap(order["order"]?.object)
        fields["client_pickup"] = .string("Client Delivery")
        order["order"] = .object(fields)
        var package = CocPackage(document: try CocDocument(json: .object(order), path: "document"),
                                 config: try Golden.package("ma-filled").config)
        let transported = try field("transported_by", in: package)
        XCTAssertEqual(package.value(transported), "Client Delivery")
        package.set(transported, to: "GAMA Pickup")
        XCTAssertEqual(package.state.fields["transported_by"], "GAMA Pickup")
    }

    func testDownloadedContact() throws {
        func contact(_ name: String, _ order: [String: String]) throws -> String? {
            let golden = try Golden.package(name)
            var document = try XCTUnwrap(golden.document.json.object), fields = try XCTUnwrap(document["order"]?.object)
            for (field, value) in order { fields[field] = .string(value) }
            document["order"] = .object(fields)
            return CocPackage(document: try CocDocument(json: .object(document), path: "document"), config: golden.config).downloadedContact?.id
        }
        XCTAssertNil(try contact("ma-filled", [:]))
        XCTAssertEqual(try contact("ma-filled", ["contact_email": "pat@example.com", "contact_phone": "555-0101"]), "5")
        XCTAssertNil(try contact("ma-filled", ["contact_email": "pat@example.com", "contact_phone": "555-0102"]), "someone else's phone")
        XCTAssertNil(try contact("ma-filled", ["contact_email": "pat@example.com"]), "choosing Pat would add the phone")
        XCTAssertNil(try contact("ny-filled", [:]))
        XCTAssertEqual(try contact("ny-filled", ["requested_by_id": "1"]), "1")
        XCTAssertNil(try contact("ny-filled", ["requested_by_id": "2"]))
    }

    func testOptions() throws {
        let config = try XCTUnwrap(Golden.package("ma-filled").config), package = try Golden.package("ma-filled")
        XCTAssertEqual(config.options(try field("transported_by", in: package)),
                       ["GAMA Pickup", "Client Delivery", "3rd Party Transport"])
        XCTAssertEqual(config.options(try XCTUnwrap(config.form.sampleFields.last)), ["Solvent 1", "Solvent 2", "Solvent 3"])
        XCTAssertEqual(config.options(try field("agent1_name", in: package)), [])
        let lost = try FormField(json: JSONValue(data: Data(#"{"id": "a", "label": "A", "type": "choice", "options_from": "lab.nothing.here"}"#.utf8)),
                                 path: "field")
        XCTAssertEqual(config.options(lost), [])
    }

    func testDatesAndTimes() throws {
        for (type, text) in [(FieldType.date, "2026-12-24"), (.time, "09:15"), (.time, "00:00"), (.datetime, "2026-12-24 17:05")] {
            let date = try XCTUnwrap(type.date(from: text), text)
            XCTAssertEqual(type.text(from: date), text)
        }
        for (type, text) in [(FieldType.date, "12/24/2026"), (.date, "26-12-24"), (.date, "2026-02-30"), (.date, ""),
                             (.time, "9:15"), (.time, "24:00"), (.time, "9:15 AM"), (.datetime, "2026-12-24"), (.text, "09:15")] {
            XCTAssertNil(type.date(from: text), text)
        }
        // 2026-12-25 03:30 GMT is still the 24th in Massachusetts
        let evening = Date(timeIntervalSince1970: 1_798_169_400), here = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        XCTAssertEqual(FieldType.date.now(evening, in: here), "2026-12-24")
        XCTAssertEqual(FieldType.time.now(evening, in: here), "22:30")
        XCTAssertEqual(FieldType.datetime.now(evening, in: here), "2026-12-24 22:30")
        // the hour that is skipped when the clocks go forward, 2027-03-14 02:30
        XCTAssertNotNil(FieldType.datetime.date(from: "2027-03-14 02:30"))
    }

    func testCheckboxAndMulti() {
        for text in ["Yes", "true", "x"] { XCTAssert(FormValue.isTicked(text)) }
        for text in [nil, "", "No"] { XCTAssertFalse(FormValue.isTicked(text)) }
        XCTAssert(FormValue.isTicked(FormValue.ticked(true)))
        XCTAssertNil(FormValue.ticked(false))

        XCTAssertEqual(FormValue.items("Ethanol, Butane"), ["Ethanol", "Butane"])
        XCTAssertEqual(FormValue.toggle("CO2", in: "Something else"), "Something else, CO2")
        XCTAssertEqual(FormValue.toggle("Butane", in: "Ethanol, Butane"), "Ethanol")
        XCTAssertNil(FormValue.toggle("Ethanol", in: "Ethanol"))
        XCTAssertEqual(FormValue.toggle("Ethanol", in: nil), "Ethanol")
    }
}
