/// What was downloaded from QBench. Never changed after download.
public struct CocDocument: JSONModel {
    public static let schemaVersion = "1.0"
    public static let kind = "coc-document"

    public let json: JSONValue
    public let generatedAt: String?
    /// Where this copy came from: builder, location, API versions, the order's last_updated.
    public let source: JSONObject
    public let lab: Lab
    public let assayColumns: [AssayColumn]
    public let order: Order
    public let samples: [Sample]

    public init(json: JSONValue, path: String = "document") throws {
        let r = try ObjectReader(json, path)
        try r.require("kind", Self.kind)
        try r.require("schema_version", Self.schemaVersion)
        for key in ["assay_columns", "samples"] where !r.object.contains(key) { throw r.wrong(key, "a list") }
        self.json = json
        generatedAt = try r.optionalString("generated_at")
        source = try r.map("source") { value, _ in value }
        lab = try r.model("lab")
        assayColumns = try r.models("assay_columns")
        order = try r.model("order")
        samples = try r.models("samples")
    }
}

public enum SignatureRole: String, CaseIterable, Sendable {
    case client, agent1, agent2, verifier1, verifier2
}

/// The lab's details as printed on the form.
public struct Lab: JSONModel {
    public let json: JSONValue
    public let name: String
    public let shortName: String?
    public let regionLabel: String?
    public let addressLine: String?
    public let licenseNumber: String?
    public let formTitle: String
    public let formNumber: String
    public let formVersion: String
    public let effectiveDate: String
    public let copyright: String?
    public let logoDataURI: String?
    public let logoURL: String?
    public let termsText: String?
    public let transportedByOptions: [String]
    /// Needed before the COC can be finalized.
    public let requiredSignatures: [SignatureRole]

    public init(json: JSONValue, path: String) throws {
        let r = try ObjectReader(json, path)
        self.json = json
        name = try r.string("name")
        shortName = try r.optionalString("short_name")
        regionLabel = try r.optionalString("region_label")
        addressLine = try r.optionalString("address_line")
        licenseNumber = try r.optionalString("license_number")
        formTitle = try r.optionalString("form_title") ?? "Chain of Custody"
        formNumber = try r.string("form_number")
        formVersion = try r.string("form_version")
        effectiveDate = try r.string("effective_date")
        copyright = try r.optionalString("copyright")
        logoDataURI = try r.optionalString("logo_data_uri")
        logoURL = try r.optionalString("logo_url")
        termsText = try r.optionalString("terms_text")
        transportedByOptions = r.object.contains("transported_by_options")
            ? try r.strings("transported_by_options") : ["Lab Pickup", "Client Delivery", "3rd Party Transport"]
        requiredSignatures = r.object.contains("required_signatures")
            ? try r.strings("required_signatures").map { role in
                guard let known = SignatureRole(rawValue: role) else {
                    throw ModelError(path: "\(path).required_signatures", message: "unknown value \"\(role)\"")
                }
                return known
            } : [.client, .agent1, .verifier1]
    }
}

/// One of the form's "Requested Assays" columns.
public struct AssayColumn: JSONModel {
    public let json: JSONValue
    public let key: String
    public let label: String
    /// Every assay that counts as this column when reading an order.
    public let assayIds: [String]
    /// The tests a tick creates. Empty: a push refuses the ticked column.
    public let createAssayIds: [String]
    /// What a ticked cell shows; nil shows the assay abbreviations.
    public let displayText: String?

    public init(json: JSONValue, path: String) throws {
        let r = try ObjectReader(json, path)
        guard r.object.contains("assay_ids") else { throw r.wrong("assay_ids", "a list") }
        self.json = json
        key = try r.string("key")
        label = try r.string("label")
        assayIds = try r.ids("assay_ids")
        createAssayIds = try r.ids("create_assay_ids")
        displayText = try r.optionalString("display_text")
    }
}

public struct Order: JSONModel {
    public let json: JSONValue
    public let id: String
    public let displayId: String?
    public let customer: Customer

    public init(json: JSONValue, path: String) throws {
        let r = try ObjectReader(json, path)
        self.json = json
        id = try r.id("id")
        displayId = try r.optionalString("display_id")
        customer = try r.model("customer")
    }

    /// A field from the config's fields.order, e.g. order["agent1_name"].
    public subscript(field: String) -> String? { json[field]?.text }
}

public struct Customer: JSONModel {
    public let json: JSONValue
    public let id: String?
    public let name: String
    public let licenseNumber: String?
    public let phone: String?
    public let addressLines: [String]
    public let contacts: [Contact]

    public init(json: JSONValue, path: String) throws {
        let r = try ObjectReader(json, path)
        self.json = json
        id = try r.optionalString("id")
        name = try r.string("name")
        licenseNumber = try r.optionalString("license_number")
        phone = try r.optionalString("phone")
        addressLines = try r.strings("address_lines")
        contacts = try r.models("contacts")
    }
}

public struct Contact: JSONModel, Identifiable {
    public let json: JSONValue
    public let id: String
    public let firstName: String?
    public let lastName: String?
    public let phone: String?
    public let email: String?

    public init(json: JSONValue, path: String) throws {
        let r = try ObjectReader(json, path)
        self.json = json
        id = try r.string("id")
        firstName = try r.optionalString("first_name")
        lastName = try r.optionalString("last_name")
        phone = try r.optionalString("phone")
        email = try r.optionalString("email")
    }

    /// An attribute by its name in the file, as the config's writeback.contact uses.
    public subscript(attribute: String) -> String? { json[attribute]?.text }
}

public struct Sample: JSONModel, Identifiable {
    public let json: JSONValue
    public let id: String
    public let displayId: String?
    /// Keys of the assay columns the sample already had tests for.
    public let requestedColumns: [String]
    public let tests: [SampleTest]

    public init(json: JSONValue, path: String) throws {
        let r = try ObjectReader(json, path)
        self.json = json
        id = try r.id("id")
        displayId = try r.optionalString("display_id")
        requestedColumns = try r.strings("requested_columns")
        tests = try r.models("tests")
    }

    /// A field from the config's fields.sample, e.g. sample["net_weight_g"].
    public subscript(field: String) -> String? { json[field]?.text }
}

public struct SampleTest: JSONModel {
    public let json: JSONValue
    public let assayId: String
    public let abbreviation: String?

    public init(json: JSONValue, path: String) throws {
        let r = try ObjectReader(json, path)
        self.json = json
        assayId = try r.id("assay_id")
        abbreviation = try r.optionalString("abbreviation")
    }
}
