import Foundation
@testable import CocCore

/// FakeQBench in tools/test_coc_push.py: just enough QBench, in memory.
final class FakeQBench: QBenchOperations, AttachmentOperations, @unchecked Sendable {  // a send makes one call at a time
    enum Failure: String, CaseIterable {
        /// Fails before anything happens.
        case down
        /// Applies the write, but the answer is lost.
        case lost
        /// QBench turns it down.
        case reject
    }

    var order: JSONObject
    /// By write number, counted from 1. Each happens once.
    var failures: [Int: Failure]
    private(set) var writes = 0
    /// The writes that were applied, as in the golden files' "calls".
    private(set) var calls: [JSONValue] = []
    private var lastId: Int

    init(_ order: JSONValue, failing failures: [Int: Failure] = [:], firstNewId: Int = 200_001) {
        self.order = order.object!
        self.failures = failures
        lastId = firstNewId - 1
    }

    private func write<T>(_ apply: () throws -> T) throws -> T {
        writes += 1
        let failure = failures.removeValue(forKey: writes)
        if failure == .down { throw QBenchError(status: nil, message: "no response (simulated)") }
        if failure == .reject { throw QBenchError(status: 400, code: .qbenchRejected, message: "rejected (simulated)") }
        let result = try apply()
        if failure == .lost { throw QBenchError(status: nil, message: "no response after sending (simulated)") }
        return result
    }

    private func newId() -> Int {
        lastId += 1
        return lastId
    }

    private(set) var samples: [JSONObject] {
        get { order["samples"]!.array!.map { $0.object! } }
        set { order["samples"] = .array(newValue.map(JSONValue.object)) }
    }

    private func index(_ sampleId: String) throws -> Int {
        guard let index = samples.firstIndex(where: { $0["id"]?.text == sampleId }) else {
            throw QBenchError(status: 404, code: .qbenchRejected, message: "no sample \(sampleId)")
        }
        return index
    }

    func getOrder(_ id: String) async throws -> JSONValue { .object(order) }

    func updateOrder(_ id: String, _ fields: JSONObject) async throws {
        try write {
            calls.append(.object(["call": .string("update_order"), "body": .object(fields)]))
            for (field, value) in fields { order[field] = value }
        }
    }

    func updateSample(_ id: String, _ fields: JSONObject) async throws {
        try write {
            let index = try index(id)
            calls.append(.object(["call": .string("update_sample"), "sample_id": .string(id), "body": .object(fields)]))
            for (field, value) in fields { samples[index][field] = value }
        }
    }

    func createSample(_ fields: JSONObject) async throws -> String {
        try write {
            let id = newId()
            calls.append(.object(["call": .string("create_sample"), "body": .object(fields), "returns": .int(id)]))
            var sample: JSONObject = ["id": .int(id), "tests": .array([])]
            for (field, value) in fields { sample[field] = value }
            samples.append(sample)
            return String(id)
        }
    }

    func createTest(sampleId: String, assayId: String) async throws -> String {
        try write {
            let id = newId(), index = try index(sampleId)
            calls.append(.object(["call": .string("create_test"), "sample_id": .string(sampleId), "assay_id": .string(assayId)]))
            let test: JSONObject = ["id": .int(id), "assay_id": .int(Int(assayId)!)]
            samples[index]["tests"] = .array(samples[index]["tests"]!.array! + [.object(test)])
            return String(id)
        }
    }

    // MARK: attachments

    /// By name, once QBench lists them.
    private(set) var attached: [String: Data] = [:]
    /// Looks at the list before a file shows in it.
    var looksBeforeListed = 0
    private var link = ""

    func isAttached(_ fileName: String, toOrder id: String) async throws -> Bool {
        guard attached[fileName] != nil else { return false }
        looksBeforeListed -= 1
        return looksBeforeListed < 0
    }

    func attachmentLink(_ fileName: String, toOrder id: String) async throws -> URL {
        try write {
            link = fileName
            return URL(string: "https://files.example.invalid/upload")!
        }
    }

    func upload(_ file: Data, to link: URL) async throws {
        try write {
            calls.append(.object(["call": .string("upload"), "name": .string(self.link)]))
            attached[self.link] = file
        }
    }

    // MARK: for the checks

    func bodies(_ call: String) -> [JSONValue] { calls.filter { $0["call"] == .string(call) }.map { $0["body"] ?? .null } }

    func count(_ call: String) -> Int { calls.filter { $0["call"] == .string(call) }.count }

    /// The assay ids on each sample, and every field, without the ids QBench gave out: equal after two sends
    /// that ended in the same place.
    var finalState: JSONValue {
        var out = order
        out["samples"] = .array(samples.map { sample in
            var sample = sample
            if sample["id"]!.text!.count >= 6 { sample["id"] = .string("new") }
            sample["tests"] = .array(sample["tests"]!.array!.map { $0["assay_id"]!.text! }.sorted().map(JSONValue.string))
            return .object(sample)
        })
        return .object(out)
    }
}
