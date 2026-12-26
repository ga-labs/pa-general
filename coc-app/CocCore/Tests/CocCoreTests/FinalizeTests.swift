import XCTest
@testable import CocCore

final class FinalizeTests: XCTestCase {
    /// The golden MA package before it was finalized, with every required signature.
    func ready() throws -> CocPackage {
        var package = try Golden.package("ma-filled")
        package.state.status = .draft
        package.state.finalizedAt = nil
        package.state.documentHash = nil
        return package
    }

    func testFinalize() throws {
        var package = try ready()
        let entries = package.state.audit.count
        XCTAssertEqual(package.finalizeProblems, [])
        XCTAssert(package.finalize(at: Date(timeIntervalSince1970: 1_798_000_000)))
        XCTAssertEqual(package.state.status, .finalized)
        XCTAssertEqual(package.state.finalizedAt, timestamp(Date(timeIntervalSince1970: 1_798_000_000)))
        XCTAssertEqual(package.state.audit.count, entries + 1)
        XCTAssertEqual(package.state.audit.last?.action, .finalized)
        XCTAssertFalse(try CocPackage(json: JSONValue(data: package.json.data(pretty: true))).wasChangedAfterFinalizing, "after saving")

        let done = package
        XCTAssertFalse(package.finalize(), "once")
        XCTAssertEqual(package, done)
        package.state.finalizedAt = timestamp(Date(timeIntervalSince1970: 1_798_000_060))
        XCTAssert(package.wasChangedAfterFinalizing)
    }

    func testEveryRequiredSignatureIsNeeded() throws {
        for role in [SignatureRole.client, .agent1, .verifier1] {
            var package = try ready()
            package.void([role])
            let before = package
            XCTAssertEqual(package.missingSignatures, [role])
            XCTAssertEqual(package.finalizeProblems, [.notSigned(role)])
            XCTAssertFalse(package.finalize())
            XCTAssertEqual(package, before)
        }
        // the second agent and verifier are optional
        var package = try ready()
        package.void([.agent2, .verifier2])
        XCTAssertEqual(package.finalizeProblems, [])
    }

    /// Changed without the app, which would have taken the signature off.
    func testBrokenSignature() throws {
        var package = try ready()
        package.set("net_weight_g", of: .downloaded("9003"), to: "9")
        XCTAssertEqual(package.finalizeProblems, [.brokenSignature("client")])
        XCTAssertFalse(package.finalize())
    }

    func testWhatSendWouldRefuse() throws {
        func problems(_ change: (inout CocPackage) -> Void) throws -> [FinalizeProblem] {
            var package = try ready()
            change(&package)
            for role in [SignatureRole.client, .agent1, .verifier1] {
                package.state.signatures[role.rawValue] = package.signature(by: role, name: "Pat Example", imagePNG: "data:")
            }
            return package.finalizeProblems
        }
        XCTAssertEqual(try problems { $0.set("net_weight_g", of: .downloaded("9003"), to: "heavy") }, [.unfinishedSamples([.downloaded("9003")])])
        var added: SampleID?
        XCTAssertEqual(try problems { added = $0.addSample() }, [.unfinishedSamples([try XCTUnwrap(added)])])
        let contact = try problems { $0.state.contactId = "nobody" }
        XCTAssertEqual(contact, [.cannotBeSent("contact nobody is not one of this customer's contacts")])
    }

    func testBlankFields() throws {
        let golden = try Golden.package("ny-filled"), config = try XCTUnwrap(golden.config)
        var package = CocPackage(document: golden.document, config: config)
        func field(_ id: String) -> FormField { config.form.sections.flatMap(\.fields).first { $0.id == id }! }
        let all = package.blankFields().map(\.id)
        XCTAssert(Set(["visit_date", "gps_id", "receipt_name", "agent1_name"]).isSubset(of: all), "\(all)")
        XCTAssert(Set(["agent2_name", "email_to", "special_instructions"]).isDisjoint(with: all), "the config lets these be blank")
        XCTAssertEqual(package.blankFields(for: .verifier1).map(\.id),
                       ["lab_arrival_time", "arrival_temp1", "arrival_temp2", "receipt_datetime"], "not the signer's own name")
        XCTAssertFalse(package.blankFields(for: .client).map(\.id).contains("gps_id"))

        package.set(field("gps_id"), to: " ")
        XCTAssertEqual(package.blankFields().map(\.id), all)
        package.set(field("gps_id"), to: "N/A")
        XCTAssertEqual(package.blankFields().map(\.id), all.filter { $0 != "gps_id" })
        package.state.contactId = try XCTUnwrap(package.document.order.customer.contacts.first).id
        XCTAssertFalse(package.blankFields().map(\.id).contains("contact"))
        XCTAssertEqual(CocPackage(document: golden.document, config: nil).blankFields(), [])
    }

    /// Whatever can be finalized, Send takes: the golden packages that coc_push.py refuses can't be.
    func testAgreesWithSend() throws {
        for name in try Golden.cases("push") {
            let package = try Golden.package(name)
            guard package.config != nil else { continue }
            var draft = package
            draft.state.status = .draft
            if !Pusher.problems(of: package).isEmpty { XCTAssertFalse(draft.finalize(), name) }
        }
        XCTAssertEqual(Pusher.problems(of: try ready()), [])
    }
}
