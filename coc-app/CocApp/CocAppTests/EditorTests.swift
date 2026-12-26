import CocCore
import PencilKit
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

    func testSignedFieldsAreLockedUntilAsked() throws {
        let editor = CocEditor(try fresh()) { _ in }
        let png = "data:image/png;base64,"
        editor.sign(.client, name: "Pat Example", imagePNG: png)
        editor.sign(.verifier1, name: "Lab Person", imagePNG: png)
        XCTAssertEqual(editor.locks([.client]), [.client])
        XCTAssertEqual(editor.locks([.agent1, .agent2]), [])
        XCTAssertEqual(editor.package.signers([.client]), ["Pat Example (Client)"])

        editor.unlock([.client])
        XCTAssertEqual(editor.locks([.client, .verifier1]), [.verifier1])
        XCTAssertNotNil(editor.package.state.signatures["client"], "stays until something changes")
        for weight in ["4", "4.5"] {
            var edited = editor.package
            edited.set("net_weight_g", of: .downloaded("9001"), to: weight)
            editor.update(edited)
        }
        XCTAssertEqual(editor.package.state.signatures.keys, ["verifier1"])
        XCTAssertEqual(editor.package.state.audit.suffix(2).map(\.action), [.signatureVoided, .fieldChanged], "typing is one entry")

        editor.sign(.client, name: "Pat Example", imagePNG: png)
        XCTAssertEqual(editor.locks([.client]), [.client], "locked again")
        editor.removeSignature(.client)
        XCTAssertEqual(editor.locks([.client]), [])
        XCTAssertEqual(editor.package.brokenSignatures, [])
    }

    /// Whatever the screen lets through, a changed value never keeps its signature.
    func testEditThatWasNotAskedAboutVoidsToo() throws {
        let editor = CocEditor(try fresh()) { _ in }
        editor.sign(.client, name: "Pat Example", imagePNG: "data:")
        var edited = editor.package
        edited.state.contactId = "5"
        editor.update(edited)
        XCTAssertNil(editor.package.state.signatures["client"])
    }

    func testSignatureImage() throws {
        let points = [CGPoint(x: 400, y: 100), CGPoint(x: 500, y: 140)].map {
            PKStrokePoint(location: $0, timeOffset: 0, size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        }
        let path = PKStrokePath(controlPoints: points, creationDate: Date())
        let drawing = PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: path)])
        XCTAssert(drawing.isSignature)
        XCTAssertFalse(PKDrawing().isSignature)
        XCTAssertNil(PKDrawing().signaturePNG)
        let png = try XCTUnwrap(drawing.signaturePNG)
        let image = try XCTUnwrap(Signature(name: "", imagePNG: png, signedAt: "", tzOffsetMin: 0, sectionHash: "").image)
        XCTAssertEqual(image.size.width, (drawing.bounds.width + 16) * 2, accuracy: 2, "just the signature")
        XCTAssertLessThan(png.count, 100_000)
    }

    func testFinalize() throws {
        var saved: CocPackage?
        let editor = CocEditor(try fresh()) { saved = $0 }
        editor.finalize()
        XCTAssertNil(saved, "not signed")
        XCTAssertEqual(editor.package.finalizeProblems.map(editor.package.text),
                       ["Client has not signed.", "Agent #1 has not signed.", "Verifying Agent has not signed."])
        for role in [SignatureRole.client, .agent1, .verifier1] { editor.sign(role, name: "Pat Example", imagePNG: "data:") }
        editor.finalize()
        XCTAssertEqual(saved?.sendStatus, .readyToSend)
        XCTAssertEqual(saved, editor.package)

        let done = editor.package
        editor.removeSignature(.client)
        editor.sign(.agent2, name: "Pat Driver", imagePNG: "data:")
        XCTAssertEqual(editor.package, done)
        XCTAssertFalse(CocEditor(done) { _ in }.wasChangedAfterFinalizing)
        var changed = done
        changed.state.contactId = "5"
        XCTAssert(CocEditor(changed) { _ in }.wasChangedAfterFinalizing)
    }

    func testBlankReminder() throws {
        let golden = try goldenPackage("ny-filled")
        var package = CocPackage(document: golden.document, config: golden.config)
        XCTAssert(try XCTUnwrap(package.blankReminder()).hasSuffix("more."), "not a whole page of them")
        XCTAssertEqual(package.blankReminder(for: .verifier1), "Still blank: Time of Arrival to Lab, Lab Arrival Temperature, "
            + "Second Lab Arrival Temperature, and Date/Time.")
        for field in package.blankFields() where field.type != .contact { package.set(field, to: "N/A") }
        XCTAssertNil(package.blankReminder(for: .verifier1))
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
