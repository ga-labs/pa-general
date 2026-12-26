import Foundation

/// What Send needs from QBench. RelayClient in the app, a fake in the tests.
public protocol QBenchOperations: Sendable {
    func getOrder(_ id: String) async throws -> JSONValue
    func updateOrder(_ id: String, _ fields: JSONObject) async throws
    func updateSample(_ id: String, _ fields: JSONObject) async throws
    func createSample(_ fields: JSONObject) async throws -> String
    func createTest(sampleId: String, assayId: String) async throws -> String
}

/// For the PDF on the order. Apart from the above: coc_push.py doesn't attach one.
public protocol AttachmentOperations: Sendable {
    func isAttached(_ fileName: String, toOrder id: String) async throws -> Bool
    func attachmentLink(_ fileName: String, toOrder id: String) async throws -> URL
    func upload(_ file: Data, to link: URL) async throws
}

extension RelayClient: QBenchOperations, AttachmentOperations {}

/// The PDF to put on the order when everything else is in QBench.
public struct PDFToAttach: Sendable {
    public let fileName: String
    public let file: Data
    let client: any AttachmentOperations
    /// Between looks at the order: QBench lists a file some seconds after it has arrived.
    var wait: @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(3)) }

    /// nil when no PDF can be made of the package.
    public init?(_ package: CocPackage, client: any AttachmentOperations) {
        guard let file = package.pdf else { return nil }
        self.file = file
        self.client = client
        fileName = package.pdfName
    }
}

/// The record of one press of Send (or one dry run).
public struct Attempt: Equatable, Sendable {
    public enum Result: String, Sendable {
        case sent
        /// Done, but values that changed in QBench after the download were left alone.
        case sentWithConflicts = "sent_with_conflicts"
        /// QBench turned something down; the rest was sent. Send again to retry it.
        case partial
        /// Stopped on the way. Send again to finish.
        case interrupted
        /// Nothing was tried: see problems.
        case refused
    }

    public struct Done: Equatable, Sendable {
        public var orderFields = 0
        public var samplesUpdated = 0
        public var samplesCreated = 0
        public var testsCreated = 0
        /// nil: no PDF was to be attached, as in coc_push.py.
        public var pdfAttached: Bool?
    }

    public var result = Result.interrupted
    public let startedAt: String
    public var finishedAt = ""
    public let dryRun: Bool
    public let configVersion: String?
    /// In a dry run: what would be done.
    public var done = Done()
    /// Why it was refused.
    public var problems: [String] = []
    public var conflicts: [String] = []
    public var errors: [String] = []
    public var notes: [String] = []
    /// Why it was interrupted.
    public var error: String?
    /// The same, when it was the relay or QBench.
    public var stoppedBy: QBenchError?
    /// The calls, in order.
    public var planned: [String] = []

    /// What a dry run found to be done. (`done` has only some of it then, as coc_push.py's.)
    public var toDo: Done {
        var out = done
        out.samplesCreated = planned.filter { $0.hasPrefix("create sample ") }.count
        out.testsCreated = planned.filter { $0.hasPrefix("create test ") }.count
        return out
    }

    /// As kept in the package's sync.attempts, like coc_push.py's.
    public var json: JSONObject {
        func list(_ lines: [String]) -> JSONValue { .array(lines.map(JSONValue.string)) }
        var out: JSONObject = ["started_at": .string(startedAt), "dry_run": .bool(dryRun), "result": .string(result.rawValue)]
        out["config_version"] = configVersion.map(JSONValue.string)
        if result == .refused { out["problems"] = list(problems) }
        out["error"] = error.map(JSONValue.string)
        out["finished_at"] = .string(finishedAt)
        var counts: JSONObject = ["order_fields": .int(done.orderFields), "samples_updated": .int(done.samplesUpdated),
                                  "samples_created": .int(done.samplesCreated), "tests_created": .int(done.testsCreated)]
        counts["pdf_attached"] = done.pdfAttached.map(JSONValue.bool)
        out["done"] = .object(counts)
        out["conflicts"] = list(conflicts)
        out["errors"] = list(errors)
        out["notes"] = list(notes)
        return out
    }
}

/// Sends a finished COC to its QBench order: `push` in coc_push.py, whose top explains the steps. Safe to repeat:
/// it re-reads the order first and skips what is already there, so sending again is the way out of any failure.
/// Values changed in QBench after the download are never overwritten, and nothing is ever deleted.
public enum Pusher {
    public struct Outcome: Sendable {
        /// The package with its sync brought up to date. Unchanged by a dry run.
        public let package: CocPackage
        public let attempt: Attempt
        /// Set when the final state could not be saved. Sending again is still safe.
        public let saveError: (any Error)?

        init(package: CocPackage, attempt: Attempt, saveError: (any Error)?) {
            self.package = package
            self.attempt = attempt
            self.saveError = saveError
        }

        /// Not even tried, for a reason outside the package. Nothing is recorded.
        public init(package: CocPackage, refused why: String) {
            var attempt = Attempt(startedAt: timestamp(), dryRun: true, configVersion: package.config?.configVersion)
            attempt.result = .refused
            attempt.problems = [why]
            self.init(package: package, attempt: attempt, saveError: nil)
        }
    }

    /// What Send would refuse the COC for, apart from not being finalized. Found without calling QBench.
    public static func problems(of package: CocPackage) -> [String] {
        guard let config = package.config else { return ["the package has no location config"] }
        var push = Push(package: package, config: config, client: NoQBench(), attempt: Attempt(startedAt: "", dryRun: true, configVersion: nil),
                        log: { _ in }, save: { _ in })
        push.validate()
        return push.attempt.problems
    }

    /// Uses the config in the package; `configIfMissing` is for packages made by coc_build.py, which have none.
    /// `pdf` goes on the order last, once all data is in QBench; without it the COC isn't sent.
    /// `save` is called after every step that must not be forgotten. `log` gets a line per call.
    public static func push(_ package: CocPackage, client: some QBenchOperations, configIfMissing: LocationConfig? = nil,
                            pdf: PDFToAttach? = nil, dryRun: Bool = false, allowDraft: Bool = false, log: @escaping @Sendable (String) -> Void = { _ in },
                            save: @escaping @Sendable (CocPackage) throws -> Void) async -> Outcome {
        let config = package.config ?? configIfMissing
        let start = Attempt(startedAt: timestamp(), dryRun: dryRun, configVersion: config?.configVersion)
        var attempt = start
        var package = package

        if let config {
            var push = Push(package: package, config: config, client: client, attempt: start, log: log, save: save)
            push.pdf = pdf
            push.validate()
            if package.state.status != .finalized && !allowDraft {
                push.attempt.problems.insert("the COC is not finalized (signed); finish it first", at: 0)
            }
            if push.attempt.problems.isEmpty {
                do {
                    if !dryRun {
                        push.package.sync.status = .sending
                        try push.save()
                    }
                    try await push.run()
                    push.attempt.result = !push.attempt.errors.isEmpty ? .partial
                        : !push.attempt.conflicts.isEmpty ? .sentWithConflicts : .sent
                } catch {
                    push.attempt.result = .interrupted
                    push.attempt.error = error.localizedDescription
                    push.attempt.stoppedBy = error as? QBenchError
                }
            } else {
                push.attempt.result = .refused
            }
            (package, attempt) = (push.package, push.attempt)
        } else {
            attempt.problems = ["the package has no location config"]
            attempt.result = .refused
        }
        attempt.finishedAt = timestamp()
        if dryRun { return Outcome(package: package, attempt: attempt, saveError: nil) }

        package.sync.attempts.append(attempt.json)
        switch attempt.result {
        case .sent, .sentWithConflicts:
            package.sync.status = attempt.result == .sent ? .sent : .sentWithConflicts
            package.sync.lastSentAt = attempt.finishedAt
        case .partial, .interrupted:
            package.sync.status = package.sync.anythingApplied ? .partial : .notSent
        case .refused:
            break  // nothing was tried, so the status stays as it was
        }
        do {
            try save(package)
            return Outcome(package: package, attempt: attempt, saveError: nil)
        } catch {
            return Outcome(package: package, attempt: attempt, saveError: error)
        }
    }
}

/// For the checks that are made before any call.
private struct NoQBench: QBenchOperations {
    struct NotCalled: Error {}
    func getOrder(_ id: String) async throws -> JSONValue { throw NotCalled() }
    func updateOrder(_ id: String, _ fields: JSONObject) async throws { throw NotCalled() }
    func updateSample(_ id: String, _ fields: JSONObject) async throws { throw NotCalled() }
    func createSample(_ fields: JSONObject) async throws -> String { throw NotCalled() }
    func createTest(sampleId: String, assayId: String) async throws -> String { throw NotCalled() }
}

extension Sync {
    var anythingApplied: Bool {
        !newSampleIds.isEmpty || !createdTests.isEmpty || attempts.contains { attempt in
            attempt["done"]?.object?.values.contains(where: \.isTruthy) ?? false
        }
    }
}

/// Saving failed during a send, so it stops: what is done from here on could not be recorded.
private struct SaveError: LocalizedError {
    let underlying: any Error
    var errorDescription: String? { "The COC could not be saved: \(underlying.localizedDescription)" }
}

/// `Push` in coc_push.py. The methods have the same names and order.
private struct Push<Client: QBenchOperations> {
    var package: CocPackage
    let config: LocationConfig
    let client: Client
    var attempt: Attempt
    let log: @Sendable (String) -> Void
    let saveFile: @Sendable (CocPackage) throws -> Void

    let columns: [String: AssayColumn]
    /// QBench order field -> document order field, to find what was downloaded.
    let documentOrderKey: [String: String]
    /// New samples are recognized on a re-send by this field (MA: METRC sample id).
    let key: String
    let keyV1: String

    var pdf: PDFToAttach?

    // what QBench has now
    var serverSamples: [String: JSONValue] = [:]
    var sampleByTag: [String: String] = [:]
    var serverTests: [String: Set<String>] = [:]

    var document: CocDocument { package.document }
    var state: CocState { package.state }
    var orderId: String { document.order.id }
    var dryRun: Bool { attempt.dryRun }

    init(package: CocPackage, config: LocationConfig, client: Client, attempt: Attempt,
         log: @escaping @Sendable (String) -> Void, save: @escaping @Sendable (CocPackage) throws -> Void) {
        self.package = package
        self.config = config
        self.client = client
        self.attempt = attempt
        self.log = log
        saveFile = save
        columns = Dictionary(config.assayColumns.map { ($0.key, $0) }, uniquingKeysWith: { $1 })
        documentOrderKey = Dictionary(config.orderFields.map { ($0.value, $0.key) }, uniquingKeysWith: { $1 })
        key = config.writeback.newSampleKey
        keyV1 = config.sampleFields[key] ?? key
    }

    // MARK: checks before any call

    mutating func validate() {
        var problems: [String] = []
        for ticked in state.samples.values.flatMap(\.requestedColumns) + state.newSamples.flatMap(\.requestedColumns) {
            if let column = columns[ticked] {
                if column.createAssayIds.isEmpty {
                    problems.append("column \"\(ticked)\" is ticked but has no create_assay_ids in the config")
                }
            } else {
                problems.append("column \"\(ticked)\" is ticked but not in the config")
            }
        }
        let edits = state.samples.map { ("sample \($0.key)", $0.value.fields) }
            + state.newSamples.map { ("new sample \($0.localId)", $0.fields) }
        for (label, fields) in edits {
            for name in fields.fields {
                if let spec = config.writeback.sample[name] {
                    if spec.type == .number, !WritebackValue.isNumber(fields[name]) {
                        problems.append("\(label): \(name) must be a number, got \(shown(fields[name]))")
                    }
                } else {
                    problems.append("\(label): field \"\(name)\" can't be sent (not in writeback.sample)")
                }
            }
        }
        var seen: [String: String] = [:]
        for sample in state.newSamples {
            let label = "new sample \(sample.localId)"
            if sample.localId.isEmpty { problems.append("a new sample has no local_id") }
            if let tag = display(sample.fields[key]) {
                if let other = seen[tag] {
                    problems.append("\(label): \(key) \(tag) is also used by new sample \(other)")
                } else {
                    seen[tag] = sample.localId
                }
            } else {
                problems.append("\(label): \(key) is required (it is how re-sends find the sample)")
            }
            for required in ["sample_type", "description"] where newSampleValue(required, sample.fields) == nil {
                problems.append("\(label): \(required) is required by QBench and came out empty "
                    + "(config writeback.new_sample.\(required) = \(shown(config.writeback.newSample[required])))")
            }
        }
        if let id = state.contactId, !id.isEmpty, chosenContact == nil {
            problems.append("contact \(id) is not one of this customer's contacts")
        }
        for (field, wanted) in orderValues where wanted.type == .integer {
            if let text = display(wanted.value), Int(text) == nil {
                problems.append("order \(field) must be a whole number, got \(shown(text))")
            }
        }
        if Int(orderId) == nil { problems.append("the order's id \(shown(orderId)) is not a number") }
        attempt.problems = problems
        for field in state.fields.fields where config.writeback.order[field] == nil {
            attempt.notes.append("form field \"\(field)\" has no QBench field; it stays in the package only")
        }
    }

    /// `_new_sample_template`: what the config makes of the new sample's own fields; nil when that is nothing.
    func newSampleValue(_ name: String, _ fields: EditedFields) -> String? {
        display(WritebackValue.fill(config.writeback.newSample[name] ?? "") { display(fields[$0]) ?? "" })
    }

    // MARK: the steps

    mutating func run() async throws {
        let order = try await client.getOrder(orderId)
        for sample in order["samples"]?.array ?? [] {
            guard let id = sample["id"]?.pythonText else { continue }
            serverSamples[id] = sample
            if let tag = sample[keyV1]?.text { sampleByTag[tag] = id }
            serverTests[id] = Set((sample["tests"]?.array ?? []).map { ($0["assay_id"] ?? .null).pythonText })
        }
        try await orderFields(order)
        try await existingSamples()
        let newIds = try await newSamples()
        try await tests(newIds)
        if attempt.errors.isEmpty { try await attachPDF() }
    }

    enum Decision: Equatable {
        case skip
        /// nil: clear it.
        case send(String?)
    }

    /// The conflict rule: send ours only if QBench still has what was downloaded.
    mutating func threeWay(_ label: String, ours: String?, original: String?, server: String?) -> Decision {
        let ours = display(ours)
        if same(ours, server) { return .skip }  // already in QBench: sent before, or nobody changed it
        if !same(server, original) {
            attempt.conflicts.append("\(label): changed in QBench since download "
                + "(was \(shown(original)), now \(shown(server))); iPad value \(shown(ours)) not sent")
            return .skip
        }
        return .send(ours)
    }

    var chosenContact: Contact? { package.chosenContact }

    /// QBench order field -> the iPad's value: edited form fields, then the chosen contact.
    var orderValues: OrderedMap<(value: String?, type: WritebackType)> {
        var wanted = OrderedMap<(value: String?, type: WritebackType)>()
        for field in state.fields.fields {
            if let spec = config.writeback.order[field] { wanted[spec.field] = (state.fields[field], spec.type) }
        }
        if let contact = chosenContact {
            for (attribute, spec) in config.writeback.contact { wanted[spec.field] = (contact[attribute], spec.type) }
        }
        return wanted
    }

    mutating func orderFields(_ order: JSONValue) async throws {
        var payload = JSONObject()
        for (field, wanted) in orderValues {
            let decision = threeWay("order \(field)", ours: wanted.value,
                                    original: document.order[documentOrderKey[field] ?? field], server: order[field]?.text)
            if case .send(let value) = decision { payload[field] = WritebackValue.toAPI(value, wanted.type) }
        }
        guard !payload.isEmpty else { return }
        let id = orderId, client = client, fields = payload
        let updated: Void? = try await step("update order \(id): \(names(payload))") { try await client.updateOrder(id, fields) }
        if updated != nil || dryRun { attempt.done.orderFields += payload.count }
    }

    mutating func existingSamples() async throws {
        let documentSamples = Dictionary(document.samples.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        for (id, entry) in state.samples {
            guard let server = serverSamples[id] else {
                if !entry.fields.isEmpty || !entry.requestedColumns.isEmpty {
                    attempt.errors.append("sample \(id) is no longer on order \(orderId); its changes were not sent")
                }
                continue
            }
            var payload = JSONObject()
            for name in entry.fields.fields {
                guard let spec = config.writeback.sample[name] else { continue }  // refused by validate
                let decision = threeWay("sample \(id) \(spec.field)", ours: entry.fields[name],
                                        original: documentSamples[id]?[name], server: server[spec.field]?.text)
                if case .send(let value) = decision { payload[spec.field] = WritebackValue.toAPI(value, spec.type) }
            }
            guard !payload.isEmpty else { continue }
            let client = client, fields = payload
            let updated: Void? = try await step("update sample \(id): \(names(payload))") {
                try await client.updateSample(id, fields)
            }
            // coc_push.py counts it even when QBench turned it down
            if updated != nil || dryRun { attempt.done.samplesUpdated += 1 }
        }
    }

    /// Returns local id -> QBench id.
    mutating func newSamples() async throws -> [String: String] {
        var ids: [String: String] = [:]
        for sample in state.newSamples {
            let local = sample.localId
            guard let tag = display(sample.fields[key]) else { continue }  // refused by validate
            let known = package.sync.newSampleIds[local]
            if let known, serverSamples[known] != nil {
                ids[local] = known
                continue
            }
            if let found = sampleByTag[tag] {  // created on an earlier attempt, maybe without us hearing back
                ids[local] = found
                if known == nil {
                    attempt.notes.append("new sample \(tag): already on the order as \(found), not created again")
                    if !dryRun {
                        package.sync.newSampleIds[local] = found
                        try save()
                    }
                }
                continue
            }
            if let known {
                attempt.errors.append("new sample \(tag): was created as \(known) but is no longer on the order; "
                    + "not re-created (check QBench)")
                continue
            }
            var body: JSONObject = [
                "order_id": .int(Int(orderId) ?? 0),
                "sample_type": .string(newSampleValue("sample_type", sample.fields) ?? ""),
                "description": .string(newSampleValue("description", sample.fields) ?? ""),
            ]
            for name in sample.fields.fields {
                if let spec = config.writeback.sample[name], let value = display(sample.fields[name]) {
                    body[spec.field] = WritebackValue.toAPI(value, spec.type)
                }
            }
            let client = client, fields = body
            if let newId = try await step("create sample \(tag)", { try await client.createSample(fields) }) {
                ids[local] = newId
                package.sync.newSampleIds[local] = newId
                serverTests[newId] = []
                attempt.done.samplesCreated += 1
                try save()
            } else if dryRun {
                ids[local] = "<new \(tag)>"
            }
        }
        return ids
    }

    mutating func tests(_ newIds: [String: String]) async throws {
        let documentColumns = Dictionary(document.samples.map { ($0.id, $0.requestedColumns) }, uniquingKeysWith: { $1 })
        var targets: [(id: String, ticked: [String])] = []
        for (id, entry) in state.samples where serverSamples[id] != nil { targets.append((id, entry.requestedColumns)) }
        for sample in state.newSamples {
            if let id = newIds[sample.localId] { targets.append((id, sample.requestedColumns)) }
        }
        for (id, ticked) in targets {
            for column in Set(documentColumns[id] ?? []).subtracting(ticked).sorted() {
                attempt.notes.append("sample \(id): \(column) was unticked but already has tests in QBench; not removed")
            }
            for column in ticked {
                for assay in columns[column]?.createAssayIds ?? [] where !serverTests[id, default: []].contains(assay) {
                    let client = client
                    let test = try await step("create test assay \(assay) (\(column)) on sample \(id)") {
                        try await client.createTest(sampleId: id, assayId: assay)
                    }
                    guard let test else { continue }
                    package.sync.createdTests["\(id):\(assay)"] = test
                    serverTests[id, default: []].insert(assay)
                    attempt.done.testsCreated += 1
                    try save()
                }
            }
        }
    }

    mutating func attachPDF() async throws {
        guard let pdf, package.sync.pdf?.attachedAt == nil else { return }
        attempt.done.pdfAttached = false
        var sent = package.sync.pdf ?? SentPDF(fileName: pdf.fileName)
        let id = orderId, name = sent.fileName

        func attached(_ sent: SentPDF) throws {
            package.sync.pdf = sent
            package.sync.pdf?.attachedAt = timestamp()
            attempt.done.pdfAttached = true
            try save()
        }
        /// Whether it is on the order after all. When it was sent just now, looks until QBench has had the time to
        /// list it: 10 seconds when tried.
        func isThere(_ sent: SentPDF) async throws -> Bool {
            guard let tried = sent.triedAt.flatMap(date(timestamp:)) else { return false }
            for look in 1...8 {
                if try await pdf.client.isAttached(name, toOrder: id) { return true }
                if look == 8 || Date().timeIntervalSince(tried) > 20 { break }
                try await pdf.wait()
            }
            return false
        }

        if !dryRun, try await isThere(sent) {
            attempt.notes.append("\(name): already on the order, not attached again")
            return try attached(sent)
        }
        let link = try await step("attach \(name)") { try await pdf.client.attachmentLink(name, toOrder: id) }
        guard let link else { return }
        sent.triedAt = timestamp()
        package.sync.pdf = sent
        try save()
        do {
            try await pdf.client.upload(pdf.file, to: link)
        } catch let error as QBenchError {
            if let status = error.status, status < 500 {  // turned down, so there is nothing to look for
                package.sync.pdf?.triedAt = nil
                try save()
                throw error
            }
            // it may have arrived all the same. The next send looks again
            guard try await isThere(sent) else { throw error }
        }
        try attached(sent)
    }

    // MARK: one call

    /// nil in a dry run, and when QBench turned down just this call: that is noted, and the send goes on. A failure
    /// that the other calls would meet too is thrown and stops it.
    mutating func step<T>(_ description: String, _ call: () async throws -> T) async throws -> T? {
        attempt.planned.append(description)
        if dryRun {
            log("would \(description)")
            return nil
        }
        do {
            let result = try await call()
            log("done \(description)")
            return result
        } catch let error as QBenchError where !error.stopsSend {
            attempt.errors.append("\(description): \(error.message)")
            return nil
        }
    }

    func save() throws {
        do { try saveFile(package) } catch { throw SaveError(underlying: error) }
    }

    func names(_ payload: JSONObject) -> String { payload.keys.sorted().joined(separator: ", ") }
}

/// `text()` of a value from the form.
private func display(_ value: String?) -> String? {
    guard let value = value?.trimmed, !value.isEmpty else { return nil }
    return value
}

private func shown(_ value: String?) -> String { value.map { "\"\($0)\"" } ?? "empty" }

/// By code point, as in Python: Swift's == also takes different spellings of an accented letter as equal.
private func same(_ a: String?, _ b: String?) -> Bool {
    switch (a, b) {
    case (nil, nil): true
    case (let a?, let b?): a.utf8.elementsEqual(b.utf8)
    default: false
    }
}
