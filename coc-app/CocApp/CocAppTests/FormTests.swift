import CocCore
import XCTest
@testable import CocApp

final class FormTests: XCTestCase {
    func testContacts() throws {
        let contacts = try goldenPackage("ma-filled").document.order.customer.contacts
        XCTAssertEqual(contacts.map(\.fullName), ["Lee Another", "Pat Example"])
        XCTAssertEqual(contacts[1].details, "pat@example.com · 555-0101")
        let found = ["": 2, " ": 2, "PAT": 1, "ex pat": 1, "0102": 1, "example.com": 2, "lee pat": 0, "zoe": 0]
        for (search, count) in found { XCTAssertEqual(contacts.filter { $0.matches(search) }.count, count, search) }

        let bare = try Contact(json: JSONValue(data: Data(#"{"id": "8", "first_name": null, "email": "José@example.com"}"#.utf8)), path: "contact")
        XCTAssertEqual(bare.fullName, "José@example.com")
        XCTAssert(bare.matches("jose"))
        XCTAssertEqual(try Contact(json: JSONValue(data: Data(#"{"id": "9"}"#.utf8)), path: "contact").fullName, "No name")
    }

    /// What the signing screen says must be what the signature locks.
    func testWhatASignatureCovers() throws {
        let ma = try XCTUnwrap(goldenPackage("ma-filled").config), pa = try XCTUnwrap(goldenPackage("ny-filled").config)
        XCTAssertEqual(ma.covered(by: .client), ["Client Information", "Notes (except Sample Intake Notes)", "the samples and their tests"])
        XCTAssertEqual(ma.covered(by: .agent2), ["Transportation Details (except Arrival Time)"])
        XCTAssertEqual(pa.covered(by: .agent1), ["Sampler Information", "Equipment and Temperatures", "Notes"])
        XCTAssertEqual(pa.covered(by: .verifier1), ["Laboratory Receipt", "the lab's details of the samples"])
    }

    func testDisplay() {
        XCTAssertEqual(FieldType.text.display(nil), "Not set")
        XCTAssertEqual(FieldType.checkbox.display(nil), "No")
        XCTAssertEqual(FieldType.choice.display("Client Delivery"), "Client Delivery")
        XCTAssertEqual(FieldType.date.display("12/24/2026"), "12/24/2026", "as it is in QBench")
        XCTAssert(FieldType.date.display("2026-12-24").contains("24"), "the same day in every time zone")
        XCTAssert(FieldType.time.display("09:15").contains("9:15"))
    }

    /// The strip at the top of a COC.
    func testSteps() throws {
        var package = try goldenPackage("ny-filled")
        func marks() -> [CocStep.Mark] { CocStep.allCases.map(package.mark) }
        XCTAssertEqual(marks(), [.done, .done, .done, .current])
        XCTAssertNil(package.signedCount)
        package.sync.status = .partial
        XCTAssertEqual(marks().last, .attention)
        package.sync.status = .sentWithConflicts
        XCTAssertEqual(marks(), [.done, .done, .done, .done])

        package.sync.status = .notSent
        package.state.status = .draft
        let signatures = package.state.signatures, required = package.document.lab.requiredSignatures
        package.state.signatures = [:]
        XCTAssertFalse(package.blankFields().isEmpty)
        XCTAssertEqual(marks(), [.current, .upcoming, .upcoming, .upcoming])
        XCTAssertEqual(package.signedCount, "0 of \(required.count)")
        let signature = try XCTUnwrap(signatures.values.first)
        for role in required { package.state.signatures[role.rawValue] = signature }
        XCTAssertEqual(marks(), [.done, .done, .current, .upcoming], "blank fields stop nobody")
        XCTAssertEqual(package.signedCount, "\(required.count) of \(required.count)")
    }
}
