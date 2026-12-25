import CocCore
import XCTest
@testable import CocApp

final class FakeStorage: EnrollmentStorage, @unchecked Sendable {
    struct Broken: LocalizedError { var errorDescription: String? { "broken" } }
    var saved: Enrollment?
    var canLoad = true, canCheck = true, canSave = true

    func load() throws -> Enrollment? {
        if !canLoad { throw Broken() }
        return saved
    }

    func save(_ enrollment: Enrollment) throws {
        if !canSave { throw Broken() }
        saved = enrollment
    }

    func checkWritable() throws { if !canCheck { throw Broken() } }
}

func enrollment(_ name: String) -> Enrollment {
    let json = #"{"relay": "\#(AppModel.relay)", "deviceToken": "token-\#(name)", "deviceName": "\#(name)", "locations": ["ma"]}"#
    return try! JSONDecoder().decode(Enrollment.self, from: Data(json.utf8))
}

@MainActor
final class EnrollmentTests: XCTestCase {
    func testEnrolling() async {
        let storage = FakeStorage()
        let model = AppModel(storage: storage) { code in
            XCTAssertEqual(code, "7t0e-kxy0-z539")
            return enrollment("iPad 1")
        }
        XCTAssertEqual(model.state, .notEnrolled)
        let worked = await model.enroll(code: "7t0e-kxy0-z539")
        XCTAssert(worked)
        XCTAssertEqual(model.state, .enrolled(enrollment("iPad 1")))
        XCTAssertEqual(AppModel(storage: storage).state, .enrolled(enrollment("iPad 1")), "still enrolled after a restart")
    }

    func testFailuresSayWhatToDoAndKeepTheOldEnrollment() async {
        let cases: [(QBenchError, String)] = [
            (QBenchError(status: 400, code: .badCode, message: "x"), "ask the admin for a new one"),
            (QBenchError(status: nil, message: "x"), "may have been used up"),
            (QBenchError(status: 500, code: .relayError, message: "x"), "may have been used up"),
            (QBenchError(status: 429, message: "x"), "Wait a minute"),
        ]
        for (error, words) in cases {
            let storage = FakeStorage()
            storage.saved = enrollment("old")
            let model = AppModel(storage: storage) { _ in throw error }
            let worked = await model.enroll(code: "7T0E-KXY0-Z539")
            XCTAssertFalse(worked)
            XCTAssert(model.problem?.contains(words) == true, "\(model.problem ?? "nothing")")
            XCTAssertEqual(model.state, .enrolled(enrollment("old")))
            XCTAssertEqual(storage.saved, enrollment("old"))
            XCTAssertFalse(model.isEnrolling)
        }
    }

    func testCodeIsNotUsedWhenItCouldntBeSaved() async {
        let storage = FakeStorage()
        storage.canCheck = false
        let model = AppModel(storage: storage) { _ in
            XCTFail("the code was used")
            return enrollment("x")
        }
        let worked = await model.enroll(code: "7T0E-KXY0-Z539")
        XCTAssertFalse(worked)
        XCTAssert(model.problem?.contains("not used") == true)
    }

    func testSaveFailureNamesTheDeviceToBlock() async {
        let storage = FakeStorage()
        storage.canSave = false
        let model = AppModel(storage: storage) { _ in enrollment("iPad 7") }
        await model.enroll(code: "7T0E-KXY0-Z539")
        XCTAssertEqual(model.state, .notEnrolled)
        XCTAssert(model.problem?.contains("iPad 7") == true)
    }

    func testUnreadableKeychainIsNotTakenAsNotEnrolled() {
        let storage = FakeStorage()
        storage.saved = enrollment("iPad 1")
        storage.canLoad = false
        let model = AppModel(storage: storage)
        XCTAssertEqual(model.state, .unavailable("broken"))
        storage.canLoad = true
        model.load()
        XCTAssertEqual(model.state, .enrolled(enrollment("iPad 1")))
    }

    func testMovedRelay() throws {
        let storage = FakeStorage(), old = try XCTUnwrap(URL(string: "https://old.example.com"))
        storage.saved = enrollment("iPad 1").at(old)
        XCTAssertEqual(AppModel(storage: storage).state, .enrolled(enrollment("iPad 1")), "the address built into the app is used")
    }

    func testCodeLength() {
        for good in ["7T0E-KXY0-Z539", "7t0ekxy0z539", " 7T0E KXY0 Z539 "] { XCTAssert(AppModel.isComplete(code: good), good) }
        for bad in ["", "7T0E-KXY0-Z53", "7T0E-KXY0-Z5391"] { XCTAssertFalse(AppModel.isComplete(code: bad), bad) }
    }

    /// The real Keychain, under a name of its own.
    func testKeychain() throws {
        let keychain = EnrollmentKeychain(service: "com.greenanalyticslabs.coc.tests")
        try keychain.delete()
        XCTAssertNil(try keychain.load())
        try keychain.checkWritable()
        XCTAssertNil(try keychain.load(), "the check leaves nothing behind")
        try keychain.save(enrollment("one"))
        try keychain.save(enrollment("two"))
        XCTAssertEqual(try keychain.load(), enrollment("two"))

        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: keychain.service,
                                      kSecReturnAttributes: true, kSecMatchLimit: kSecMatchLimitAll]
        var found: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, &found), errSecSuccess)
        let items = try XCTUnwrap(found as? [[CFString: Any]])
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0][kSecAttrAccessible] as? String, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        XCTAssertNotEqual(items[0][kSecAttrSynchronizable] as? Bool, true, "not in iCloud")
        try keychain.delete()
        XCTAssertNil(try keychain.load())
    }
}
