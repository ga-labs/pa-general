import CocCore
import XCTest
@testable import CocApp

final class FormTests: XCTestCase {
    func testDisplay() {
        XCTAssertEqual(FieldType.text.display(nil), "Not set")
        XCTAssertEqual(FieldType.checkbox.display(nil), "No")
        XCTAssertEqual(FieldType.choice.display("Client Delivery"), "Client Delivery")
        XCTAssertEqual(FieldType.date.display("12/24/2026"), "12/24/2026", "as it is in QBench")
        XCTAssert(FieldType.date.display("2026-12-24").contains("24"), "the same day in every time zone")
        XCTAssert(FieldType.time.display("09:15").contains("9:15"))
    }
}
