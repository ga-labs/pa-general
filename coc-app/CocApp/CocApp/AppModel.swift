import CocCore
import Foundation
import Observation

/// Whether this iPad is enrolled, and enrolling it.
@MainActor @Observable
final class AppModel {
    enum State: Equatable {
        case notEnrolled
        case enrolled(Enrollment)
        /// The Keychain couldn't be read, which doesn't mean the iPad isn't enrolled.
        case unavailable(String)
    }

    /// The AWS relay (RelayUrl of the coc-relay stack). Not a secret: it answers enrolled iPads only.
    nonisolated static let relay: URL = {
        #if DEBUG
        // a relay on the Mac, for trying the app in the simulator
        if let local = ProcessInfo.processInfo.environment["COC_RELAY_URL"].flatMap(URL.init) { return local }
        #endif
        return URL(string: "https://m57qsdwb2f.execute-api.us-east-1.amazonaws.com")!
    }()

    private(set) var state = State.notEnrolled
    private(set) var isEnrolling = false
    /// Why the last try to enroll failed.
    var problem: String?

    private let storage: any EnrollmentStorage
    private let redeem: @Sendable (String) async throws -> Enrollment

    init(storage: any EnrollmentStorage = EnrollmentKeychain(),
         redeem: @escaping @Sendable (String) async throws -> Enrollment = { code in
             try await RelayClient.enroll(relay: AppModel.relay, code: code)
         }) {
        self.storage = storage
        self.redeem = redeem
        load()
    }

    func load() {
        do {
            // always this version's address, not the one it was enrolled at
            state = try storage.load().map { .enrolled($0.at(Self.relay)) } ?? .notEnrolled
        } catch {
            state = .unavailable(error.localizedDescription)
        }
    }

    /// Returns whether it worked. An enrollment this iPad already has stays until the new one is saved.
    @discardableResult
    func enroll(code: String) async -> Bool {
        guard !isEnrolling else { return false }
        isEnrolling = true
        problem = nil
        defer { isEnrolling = false }
        do {
            try storage.checkWritable()
        } catch {
            problem = "This iPad can't save an enrollment right now, so the code was not used. \(error.localizedDescription)"
            return false
        }
        let enrollment: Enrollment
        do {
            enrollment = try await redeem(code)
        } catch {
            problem = Self.explain(error)
            return false
        }
        do {
            try storage.save(enrollment)
        } catch {
            problem = "The code was accepted, but the enrollment could not be saved. Ask the admin to block "
                + "\"\(enrollment.deviceName)\" and make a new code. \(error.localizedDescription)"
            return false
        }
        state = .enrolled(enrollment)
        return true
    }

    /// A code has 12 letters and digits. The relay itself ignores case, spaces and dashes.
    static func isComplete(code: String) -> Bool { code.filter { $0.isLetter || $0.isNumber }.count == 12 }

    private static func explain(_ error: any Error) -> String {
        guard let error = error as? QBenchError else { return error.localizedDescription }
        switch (error.code, error.status) {
        case (.badCode, _):
            return "This code is wrong, already used or expired. Check it, or ask the admin for a new one."
        case (_, nil), (_, (500...)?):
            return "There was no answer, and the code may have been used up. Check the internet connection and try "
                + "again. If the code is then refused, ask the admin to block this iPad's name and make a new code."
        case (_, 429):
            return "Too many tries. Wait a minute, then try again."
        default:
            return error.message
        }
    }
}
