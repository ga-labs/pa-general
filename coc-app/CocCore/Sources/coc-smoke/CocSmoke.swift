import CocCore
import Foundation

let usage = """
    Try the deployed relay with the app's own code: enroll, download an order, send, send again.
    Run it from the repo's top folder. The Swift version of relay/smoke.py.

      swift run --package-path coc-app/CocCore coc-smoke enroll --url <RelayUrl> --code XXXX-XXXX-XXXX
      swift run --package-path coc-app/CocCore coc-smoke read --order 35
      swift run --package-path coc-app/CocCore coc-smoke send --order 35 --sample 203 --new-sample

    read changes nothing. send writes a lab weight and initials to the sample; with --new-sample it also adds a
    sample with one test to the order. Then the PDF is attached. The COC gets made-up signatures. send works only on a location with "sandbox" in its name.
    The device token (relay-swift.json) and the packages (swift-cocs) are kept in private/, which git ignores.
    """

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

@main
struct CocSmoke {
    static let folder = URL(fileURLWithPath: "private", isDirectory: true)
    static let tokenFile = folder.appendingPathComponent("relay-swift.json")

    static func main() async {
        do {
            let arguments = Array(CommandLine.arguments.dropFirst())
            guard let command = arguments.first else { throw Failure(usage) }
            guard FileManager.default.fileExists(atPath: "coc-app/coc-schema.json") else {
                throw Failure("run this from the repo's top folder")
            }
            func option(_ name: String) throws -> String {
                guard let index = arguments.firstIndex(of: "--" + name), index + 1 < arguments.count else {
                    throw Failure("--\(name) is missing\n\n\(usage)")
                }
                return arguments[index + 1]
            }
            switch command {
            case "enroll":
                guard let url = URL(string: try option("url")) else { throw Failure("--url is not an address") }
                try await enroll(url, code: option("code"))
            case "read":
                _ = try await download(client(), option("order"))
            case "send":
                try await send(client(), option("order"), sampleId: option("sample"),
                               newSample: arguments.contains("--new-sample"))
            default: throw Failure(usage)
            }
        } catch {
            FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    static func enroll(_ url: URL, code: String) async throws {
        // everything that could fail here goes first: the code works only once
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: tokenFile.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw Failure("can't write \(tokenFile.path)")
        }
        let enrollment = try await RelayClient.enroll(relay: url, code: code)
        try JSONEncoder().encode(enrollment).write(to: tokenFile)
        print("enrolled as \(enrollment)")
    }

    static func client() throws -> CountingClient {
        guard let saved = try? Data(contentsOf: tokenFile), !saved.isEmpty else { throw Failure("not enrolled yet; run enroll first") }
        let enrollment = try JSONDecoder().decode(Enrollment.self, from: saved)
        guard let location = enrollment.locations.first(where: { $0.contains("sandbox") }) else {
            throw Failure("\(enrollment) has no sandbox location")
        }
        return CountingClient(relay: RelayClient(enrollment, location: location))
    }

    static func download(_ client: CountingClient, _ orderId: String) async throws -> CocPackage {
        let started = Date()
        let (package, warnings) = try await client.relay.download(orderId: orderId, appVersion: "1.0")
        let order = package.document.order
        print("""
            config \(package.config?.configVersion ?? "-"); order \(order.displayId ?? order.id): \
            \(package.document.samples.count) samples, \(order.customer.contacts.count) contacts \
            (\(String(format: "%.1f", Date().timeIntervalSince(started))) s)
            """)
        for warning in warnings { print("warning: \(warning)") }
        for coc in try await client.relay.submittedCOCs(ofOrder: orderId) { print("already submitted: \(coc.fileName)") }
        return package
    }

    static func send(_ client: CountingClient, _ orderId: String, sampleId: String, newSample: Bool) async throws {
        guard client.relay.location.contains("sandbox") else { throw Failure("\(client.relay.location) is not a sandbox") }
        let store = try PackageStore(folder: folder.appendingPathComponent("swift-cocs", isDirectory: true))
        var package = try await download(client, orderId)
        guard let config = package.config, let sample = package.document.samples.first(where: { $0.id == sampleId }) else {
            throw Failure("sample \(sampleId) is not on order \(orderId)")
        }
        let weight = sample["lab_weight_g"] == "1.25" ? "2.50" : "1.25"  // always a change
        package.state.samples[sampleId] = SampleEntry(fields: ["lab_weight_g": weight, "lab_initials": "SWIFT"],
                                                      requestedColumns: sample.requestedColumns)
        let time = DateFormatter()
        time.dateFormat = "yyyyMMdd-HHmmss"
        time.locale = Locale(identifier: "en_US_POSIX")
        let tag = "SWIFT-" + time.string(from: Date()), column = config.assayColumns[0]
        if newSample {
            var fields = EditedFields()
            for field in config.form.sampleFields where field.requiredForNew { fields.set(field.id, to: "Swift smoke test") }
            fields.set(config.writeback.newSampleKey, to: tag)
            package.state.newSamples = [NewSample(fields: fields, requestedColumns: [column.key])]
        }
        for role in package.document.lab.requiredSignatures { package.sign(role, name: "Swift smoke test", imagePNG: "data:") }
        guard package.finalize() else { throw Failure("can't be finalized: \(package.finalizeProblems)") }
        try store.save(package)

        func push(_ label: String, dryRun: Bool = false) async throws -> (attempt: Attempt, writes: Int) {
            let before = client.writes
            // from the saved file each time, as after the app was closed
            let saved = try store.load(package.packageId)
            let outcome = await Pusher.push(saved, client: client, pdf: PDFToAttach(saved, client: client), dryRun: dryRun, save: store.save)
            if let error = outcome.saveError { throw error }
            let attempt = outcome.attempt
            print("\(label): \(attempt.result.rawValue), \(client.writes - before) write(s)")
            for line in attempt.planned + attempt.problems + attempt.conflicts + attempt.errors { print("  \(line)") }
            if let error = attempt.error { print("  stopped: \(error)") }
            return (attempt, client.writes - before)
        }

        let review = try await push("dry run", dryRun: true)
        let first = try await push("send")
        guard first.attempt.result == .sent else { throw Failure("not sent; package \(package.packageId) is in \(store.folder.path)") }
        let again = try await push("send again")

        var isListed = false
        for _ in 0..<10 where !isListed {  // QBench lists it some seconds after it has arrived
            isListed = try await client.isAttached(package.pdfName, toOrder: orderId)
            if !isListed { try await Task.sleep(for: .seconds(3)) }
        }

        let samples = try await client.getOrder(orderId)["samples"]?.array ?? []
        let saved = samples.first { $0["id"]?.text == sampleId }
        var checks = [
            ("the dry run wrote nothing and planned what was sent", review.writes == 0 && review.attempt.planned.count == first.writes),
            ("\(package.pdfName) is on the order", first.attempt.done.pdfAttached == true && isListed),
            ("sending again wrote nothing", again.attempt.result == .sent && again.writes == 0),
            ("QBench has the new weight and initials",
             saved?["lab_weight_g"]?.text == weight && saved?["lab_initials"]?.text == "SWIFT"),
        ]
        if newSample {
            let key = config.sampleFields[config.writeback.newSampleKey] ?? config.writeback.newSampleKey
            let created = samples.filter { $0[key]?.text == tag }
            let assays = created.first?["tests"]?.array?.compactMap { $0["assay_id"]?.text } ?? []
            checks.append(("the new sample \(tag) is there once, with its tests",
                           created.count == 1 && assays.sorted() == column.createAssayIds.sorted()))
        }
        for (what, ok) in checks { print((ok ? "  ok   " : "  FAIL ") + what) }
        guard checks.allSatisfy(\.1) else { throw Failure("a check failed") }
    }
}

/// The app's relay client, counting writes.
final class CountingClient: QBenchOperations, AttachmentOperations, @unchecked Sendable {  // a send makes one call at a time
    let relay: RelayClient
    private(set) var writes = 0

    init(relay: RelayClient) { self.relay = relay }

    func getOrder(_ id: String) async throws -> JSONValue { try await relay.getOrder(id) }

    func updateOrder(_ id: String, _ fields: JSONObject) async throws {
        writes += 1
        try await relay.updateOrder(id, fields)
    }

    func updateSample(_ id: String, _ fields: JSONObject) async throws {
        writes += 1
        try await relay.updateSample(id, fields)
    }

    func createSample(_ fields: JSONObject) async throws -> String {
        writes += 1
        return try await relay.createSample(fields)
    }

    func createTest(sampleId: String, assayId: String) async throws -> String {
        writes += 1
        return try await relay.createTest(sampleId: sampleId, assayId: assayId)
    }

    func isAttached(_ fileName: String, toOrder id: String) async throws -> Bool { try await relay.isAttached(fileName, toOrder: id) }

    func attachmentLink(_ fileName: String, toOrder id: String) async throws -> URL {
        writes += 1
        return try await relay.attachmentLink(fileName, toOrder: id)
    }

    /// Not counted: the link was.
    func upload(_ file: Data, to link: URL) async throws { try await relay.upload(file, to: link) }
}
