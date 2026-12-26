import Foundation

/// The one file the app keeps per COC: what was downloaded, what was filled in, and what has been sent.
public struct CocPackage: JSONModel {
    public static let schemaVersion = "1.0"
    public static let kind = "coc-package"

    private let raw: JSONObject
    public let packageId: String
    public let createdAt: String
    /// nil only in packages made by coc_build.py.
    public let config: LocationConfig?
    public let document: CocDocument
    public var state: CocState
    public var sync: Sync

    public init(json: JSONValue, path: String = "package") throws {
        let r = try ObjectReader(json, path)
        try r.require("kind", Self.kind)
        try r.require("schema_version", Self.schemaVersion)
        raw = r.object
        packageId = try r.string("package_id")
        createdAt = try r.string("created_at")
        config = r.object.contains("config") ? try r.model("config") : nil
        document = try r.model("document")
        state = try r.model("state")
        sync = try r.model("sync")
    }

    /// `new_package` in coc_push.py: nothing edited, nothing sent.
    public init(document: CocDocument, config: LocationConfig?, id: UUID = UUID(), createdAt: String = timestamp()) {
        packageId = id.uuidString.lowercased()
        self.createdAt = createdAt
        self.config = config
        self.document = document
        state = CocState()
        sync = Sync()
        var raw: JSONObject = [
            "schema_version": .string(Self.schemaVersion), "kind": .string(Self.kind),
            "package_id": .string(packageId), "created_at": .string(createdAt),
        ]
        if let config { raw["config"] = config.json }
        raw["document"] = document.json
        self.raw = raw
    }

    public init(data: Data) throws { try self.init(json: JSONValue(data: data)) }

    public var location: String? { config?.location ?? document.source["location"]?.string }

    public var json: JSONValue {
        var out = raw
        out["state"] = state.json
        out["sync"] = sync.json
        return .object(out)
    }
}

// MARK: - State

/// Edited values by field id. A field that isn't here was not edited; nil means it was cleared.
public struct EditedFields: Equatable, Sendable, ExpressibleByDictionaryLiteral {
    private var values = OrderedMap<String?>()

    public init() {}

    public init(dictionaryLiteral elements: (String, String?)...) {
        for (field, value) in elements { set(field, to: value) }
    }

    init(_ values: OrderedMap<String?>) { self.values = values }

    /// In the order they were first edited.
    public var fields: [String] { values.keys }
    public var isEmpty: Bool { values.isEmpty }

    public func isEdited(_ field: String) -> Bool { values.contains(field) }

    /// nil when it was cleared, and also when it wasn't edited: see isEdited.
    public subscript(field: String) -> String? { values[field] ?? nil }

    public mutating func set(_ field: String, to value: String?) { values[field] = .some(value) }

    /// Back to "not edited".
    public mutating func undo(_ field: String) { values[field] = nil }

    var jsonObject: JSONObject { values.mapValues { $1.map(JSONValue.string) ?? .null } }
}

extension ObjectReader {
    func editedFields(_ key: String) throws -> EditedFields {
        EditedFields(try map(key) { value, path -> String? in
            switch value {
            case .null: return nil
            case .string(let text): return text
            default: throw ModelError(path: path, message: "expected text or null, got \(value.typeName)")
            }
        })
    }
}

/// What was done on the iPad.
public struct CocState: JSONModel {
    public enum Status: String, Sendable { case draft, finalized }

    private let raw: JSONObject
    public var status: Status
    /// One of the customer's contacts, or nil for none.
    public var contactId: String?
    public var fields: EditedFields
    /// Samples that were edited or ticked, by QBench sample id.
    public var samples: OrderedMap<SampleEntry>
    public var newSamples: [NewSample]
    /// By SignatureRole.
    public var signatures: OrderedMap<Signature>
    public var audit: [AuditEntry]
    public var finalizedAt: String?
    public var documentHash: String?

    public init(json: JSONValue, path: String) throws {
        let r = try ObjectReader(json, path)
        for key in ["fields", "samples", "new_samples", "signatures", "audit"] where !r.object.contains(key) {
            throw r.wrong(key, "a value")
        }
        raw = r.object
        status = try r.choice("status")
        contactId = try r.optionalString("contact_id")
        fields = try r.editedFields("fields")
        samples = try r.modelMap("samples")
        newSamples = try r.models("new_samples")
        signatures = try r.modelMap("signatures")
        audit = try r.models("audit")
        finalizedAt = try r.optionalString("finalized_at")
        documentHash = try r.optionalString("document_hash")
    }

    /// Nothing filled in yet.
    public init() {
        raw = ["status": .null, "contact_id": .null, "fields": .null, "samples": .null, "new_samples": .null,
               "signatures": .null, "audit": .null, "finalized_at": .null, "document_hash": .null]
        status = .draft
        fields = EditedFields()
        samples = [:]
        newSamples = []
        signatures = [:]
        audit = []
    }

    public var json: JSONValue {
        var out = raw
        out.write("status", status.rawValue)
        out.write("contact_id", contactId)
        out.write("fields", fields.jsonObject)
        out.write("samples", samples.jsonObject)
        out.write("new_samples", newSamples.map(\.json))
        out.write("signatures", signatures.jsonObject)
        out.write("audit", audit.map(\.json))
        out.write("finalized_at", finalizedAt)
        out.write("document_hash", documentHash)
        return .object(out)
    }
}

/// Changes to a sample that is already in QBench.
public struct SampleEntry: JSONModel {
    private let raw: JSONObject
    public var fields: EditedFields
    /// Every ticked column, including those the sample came with.
    public var requestedColumns: [String]

    public init(json: JSONValue, path: String) throws {
        let r = try ObjectReader(json, path)
        raw = r.object
        fields = try r.editedFields("fields")
        requestedColumns = try r.strings("requested_columns")
    }

    /// Start from the document's columns: Send takes a missing one as unticked.
    public init(fields: EditedFields = EditedFields(), requestedColumns: [String]) {
        raw = ["fields": .null, "requested_columns": .null]
        self.fields = fields
        self.requestedColumns = requestedColumns
    }

    public var json: JSONValue {
        var out = raw
        out.write("fields", fields.jsonObject)
        out.write("requested_columns", requestedColumns.map(JSONValue.string))
        return .object(out)
    }
}

/// A sample added on the iPad.
public struct NewSample: JSONModel, Identifiable {
    private let raw: JSONObject
    /// Links it to its QBench id once created (sync.new_sample_ids).
    public let localId: String
    public var fields: EditedFields
    public var requestedColumns: [String]

    public var id: String { localId }

    public init(json: JSONValue, path: String) throws {
        let r = try ObjectReader(json, path)
        guard r.object.contains("fields") else { throw r.wrong("fields", "an object") }
        raw = r.object
        localId = try r.string("local_id")
        fields = try r.editedFields("fields")
        requestedColumns = try r.strings("requested_columns")
    }

    public init(localId: String = UUID().uuidString.lowercased(), fields: EditedFields = EditedFields(),
                requestedColumns: [String] = []) {
        raw = ["local_id": .string(localId), "fields": .null, "requested_columns": .null]
        self.localId = localId
        self.fields = fields
        self.requestedColumns = requestedColumns
    }

    public var json: JSONValue {
        var out = raw
        out.write("fields", fields.jsonObject)
        out.write("requested_columns", requestedColumns.map(JSONValue.string))
        return .object(out)
    }
}

public struct Signature: JSONModel {
    public let json: JSONValue
    public let name: String
    /// data:image/png;base64,...
    public let imagePNG: String
    public let signedAt: String
    /// Minutes, as JavaScript's getTimezoneOffset (300 is UTC-5).
    public let tzOffsetMin: Int?
    public let sectionHash: String

    public init(json: JSONValue, path: String) throws {
        let r = try ObjectReader(json, path)
        self.json = json
        name = try r.string("name")
        imagePNG = try r.string("image_png")
        signedAt = try r.string("signed_at")
        sectionHash = try r.string("section_hash")
        switch r.object["tz_offset_min"] {
        case nil: tzOffsetMin = nil
        case .number(let number) where number.int != nil: tzOffsetMin = number.int
        default: throw r.wrong("tz_offset_min", "a whole number")
        }
    }

    public init(name: String, imagePNG: String, signedAt: String, tzOffsetMin: Int, sectionHash: String) {
        json = .object(["name": .string(name), "image_png": .string(imagePNG), "signed_at": .string(signedAt),
                        "tz_offset_min": .int(tzOffsetMin), "section_hash": .string(sectionHash)])
        self.name = name
        self.imagePNG = imagePNG
        self.signedAt = signedAt
        self.tzOffsetMin = tzOffsetMin
        self.sectionHash = sectionHash
    }
}

public struct AuditEntry: JSONModel {
    public enum Action: String, Sendable {
        case opened, signed, finalized
        case fieldChanged = "field_changed"
        case contactChosen = "contact_chosen"
        case columnTicked = "column_ticked"
        case columnUnticked = "column_unticked"
        case sampleAdded = "sample_added"
        case sampleRemoved = "sample_removed"
        case signatureVoided = "signature_voided"
    }

    public let json: JSONValue
    public let at: String
    public let action: Action
    public let target: String?
    /// nil: not recorded. `.null`: it was empty.
    public let from: JSONValue?
    public let to: JSONValue?
    public let note: String?

    public init(json: JSONValue, path: String) throws {
        let r = try ObjectReader(json, path)
        self.json = json
        at = try r.string("at")
        action = try r.choice("action")
        target = try r.optionalString("target")
        from = r.object["from"]
        to = r.object["to"]
        note = try r.optionalString("note")
    }

    public init(at: String = timestamp(), _ action: Action, target: String? = nil, from: JSONValue? = nil,
                to: JSONValue? = nil, note: String? = nil) {
        var out: JSONObject = ["at": .string(at), "action": .string(action.rawValue)]
        out["target"] = target.map(JSONValue.string)
        out["from"] = from
        out["to"] = to
        out["note"] = note.map(JSONValue.string)
        json = .object(out)
        self.at = at
        self.action = action
        self.target = target
        self.from = from
        self.to = to
        self.note = note
    }
}

// MARK: - Sync

/// What has been sent so far. Saved after every successful call.
public struct Sync: JSONModel {
    public enum Status: String, Sendable {
        case notSent = "not_sent"
        /// Under way, or cut off: treat as partial.
        case sending
        /// Send again to finish.
        case partial
        case sent
        /// Done, but values that changed in QBench after the download were left alone.
        case sentWithConflicts = "sent_with_conflicts"
    }

    private let raw: JSONObject
    public var status: Status
    public var lastSentAt: String?
    /// NewSample.localId -> QBench sample id.
    public var newSampleIds: OrderedMap<String>
    /// "<sample id>:<assay id>" -> QBench test id.
    public var createdTests: OrderedMap<String>
    /// The PDF on the order. nil: not tried yet.
    public var pdf: SentPDF?
    /// When it was moved to the archive. nil: it wasn't, or was put back.
    public var archivedAt: String?
    /// One record per send. Its contents are for display and support, so they stay plain JSON.
    public var attempts: [JSONObject]

    public init(json: JSONValue, path: String) throws {
        let r = try ObjectReader(json, path)
        for key in ["new_sample_ids", "created_tests", "attempts"] where !r.object.contains(key) {
            throw r.wrong(key, "a value")
        }
        raw = r.object
        status = try r.choice("status")
        lastSentAt = try r.optionalString("last_sent_at")
        newSampleIds = try r.stringMap("new_sample_ids")
        createdTests = try r.stringMap("created_tests")
        pdf = r.object.contains("pdf") ? try r.model("pdf") : nil
        archivedAt = try r.optionalString("archived_at")
        guard let list = r.object["attempts"]?.array else { throw r.wrong("attempts", "a list") }
        attempts = try list.enumerated().map { try ObjectReader($1, "\(path).attempts[\($0)]").object }
    }

    /// Nothing sent yet.
    public init() {
        raw = ["status": .null, "new_sample_ids": .null, "created_tests": .null, "attempts": .null]
        status = .notSent
        newSampleIds = [:]
        createdTests = [:]
        attempts = []
    }

    public var json: JSONValue {
        var out = raw
        out.write("status", status.rawValue)
        out.write("new_sample_ids", newSampleIds.jsonObject)
        out.write("created_tests", createdTests.jsonObject)
        out.write("attempts", attempts.map(JSONValue.object))
        out.write("last_sent_at", lastSentAt)
        out["pdf"] = pdf?.json
        out["archived_at"] = archivedAt.map(JSONValue.string)
        return .object(out)
    }
}

public struct SentPDF: JSONModel {
    private let raw: JSONObject
    public let fileName: String
    /// When the file was last sent.
    public var triedAt: String?
    public var attachedAt: String?

    public init(json: JSONValue, path: String) throws {
        let r = try ObjectReader(json, path)
        raw = r.object
        fileName = try r.string("file_name")
        triedAt = try r.optionalString("tried_at")
        attachedAt = try r.optionalString("attached_at")
    }

    public init(fileName: String) {
        raw = ["file_name": .string(fileName)]
        self.fileName = fileName
    }

    public var json: JSONValue {
        var out = raw
        out.write("tried_at", triedAt)
        out.write("attached_at", attachedAt)
        return .object(out)
    }
}
