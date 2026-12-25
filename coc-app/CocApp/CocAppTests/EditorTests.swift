import CocCore
import XCTest
@testable import CocApp

@MainActor
final class EditorTests: XCTestCase {
    struct Full: Error {}

    func fresh() throws -> CocPackage {
        let golden = try goldenPackage("ma-filled")
        return CocPackage(document: golden.document, config: golden.config)
    }

    func testEveryEditIsSaved() throws {
        var saved: [CocPackage] = []
        let editor = CocEditor(try fresh()) { saved.append($0) }
        editor.open()
        editor.open()
        XCTAssertEqual(saved.map { $0.state.audit.map(\.action) }, [[.opened]], "once")

        for weight in ["4", "4.5"] {
            var edited = editor.package
            edited.set("net_weight_g", of: .downloaded("9001"), to: weight)
            editor.update(edited)
            XCTAssertEqual(saved.last, editor.package)
        }
        XCTAssertEqual(saved.count, 3)
        XCTAssertEqual(editor.package.state.audit.map(\.action), [.opened, .fieldChanged])
        editor.update(editor.package)
        XCTAssertEqual(saved.count, 3, "nothing changed")
    }

    func testFailedSaveKeepsTheEdit() throws {
        var isFull = true, saved: CocPackage?
        let editor = CocEditor(try fresh()) { if isFull { throw Full() } else { saved = $0 } }
        var edited = editor.package
        edited.state.contactId = "5"
        editor.update(edited)
        XCTAssertNotNil(editor.problem)
        XCTAssertEqual(editor.package.state.contactId, "5")
        isFull = false
        editor.save()
        XCTAssertNil(editor.problem)
        XCTAssertEqual(saved?.state.contactId, "5")
    }

    func testFinalizedStaysAsItIs() throws {
        let editor = CocEditor(try goldenPackage("ma-filled")) { _ in XCTFail("saved") }
        var edited = editor.package
        edited.state.contactId = nil
        editor.open()
        editor.update(edited)
        XCTAssertEqual(editor.package, try goldenPackage("ma-filled"))
    }
}
