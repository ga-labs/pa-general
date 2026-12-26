/// Everything that differs between labs (config/<location>.json). A package keeps the one it was
/// downloaded with, and the form and Send use only that copy.
public struct LocationConfig: JSONModel {
    public let json: JSONValue
    public let location: String
    /// Set when the config is published.
    public let configVersion: String?
    public let minAppVersion: String
    public let lab: Lab
    public let assayColumns: [AssayColumn]
    /// Document order field -> QBench v1 order field.
    public let orderFields: OrderedMap<String>
    /// Document sample field -> QBench v1 sample field.
    public let sampleFields: OrderedMap<String>
    public let writeback: Writeback
    public let form: Form

    public init(json: JSONValue, path: String = "config") throws {
        let r = try ObjectReader(json, path)
        guard r.object.contains("assay_columns") else { throw r.wrong("assay_columns", "a list") }
        self.json = json
        location = try r.string("location")
        configVersion = try r.optionalString("config_version")
        minAppVersion = try r.string("min_app_version")
        lab = try r.model("lab")
        assayColumns = try r.models("assay_columns")
        guard let fields = r.object["fields"] else { throw r.wrong("fields", "an object") }
        let f = try ObjectReader(fields, "\(path).fields")
        orderFields = try f.stringMap("order")
        sampleFields = try f.stringMap("sample")
        writeback = try r.model("writeback")
        form = try r.model("form")
    }
}

/// How a value is sent to QBench.
public enum WritebackType: String, Sendable {
    case text, number, bool, list, integer
}

/// `field_spec` in coc_push.py: a QBench v1 field and how to send it. The config may give just the field name.
public struct WritebackField: JSONModel {
    public let json: JSONValue
    public let field: String
    public let type: WritebackType

    public init(json: JSONValue, path: String) throws {
        self.json = json
        if case .string(let name) = json {
            field = name
            type = .text
            return
        }
        let r = try ObjectReader(json, path)
        field = try r.string("field")
        type = r.object.contains("type") ? try r.choice("type") : .text
    }
}

/// What Send writes to QBench.
public struct Writeback: JSONModel {
    public let json: JSONValue
    /// Form field -> order field. A form field that isn't here stays in the package.
    public let order: OrderedMap<WritebackField>
    /// Document sample field -> sample field.
    public let sample: OrderedMap<WritebackField>
    /// Attribute of the chosen contact -> order field.
    public let contact: OrderedMap<WritebackField>
    /// The sample field a re-send recognizes an already created sample by.
    public let newSampleKey: String
    /// Templates for what QBench requires on a new sample, e.g. description: "{sample_name}".
    public let newSample: OrderedMap<String>

    public init(json: JSONValue, path: String) throws {
        let r = try ObjectReader(json, path)
        for key in ["order", "sample", "new_sample"] where !r.object.contains(key) { throw r.wrong(key, "an object") }
        self.json = json
        order = try r.modelMap("order")
        sample = try r.modelMap("sample")
        contact = try r.modelMap("contact")
        newSampleKey = try r.optionalString("new_sample_key") ?? "metrc_sample_id"
        newSample = try r.stringMap("new_sample")
    }
}

/// What the app shows, in order.
public struct Form: JSONModel {
    public let json: JSONValue
    public let sections: [FormSection]
    /// Sample columns, left to right.
    public let sampleFields: [FormField]
    /// nil: see LocationConfig.signatures.
    let signatures: [FormSignature]?
    /// nil: as the app shows it. See CocPackage.pdf.
    public let print: PrintLayout?

    public init(json: JSONValue, path: String) throws {
        let r = try ObjectReader(json, path)
        for key in ["sections", "sample_fields"] where !r.object.contains(key) { throw r.wrong(key, "a list") }
        self.json = json
        sections = try r.models("sections")
        sampleFields = try r.models("sample_fields")
        signatures = r.object.contains("signatures") ? try r.models("signatures") : nil
        print = r.object.contains("print") ? try r.model("print") : nil
    }
}

public struct FormSection: JSONModel, Identifiable {
    public let json: JSONValue
    public let id: String
    public let label: String
    /// Filled in by the lab, not the client or driver.
    public let labOnly: Bool
    /// See FormField.signers.
    public let signedBy: [SignatureRole]?
    public let fields: [FormField]

    public init(json: JSONValue, path: String) throws {
        let r = try ObjectReader(json, path)
        guard r.object.contains("fields") else { throw r.wrong("fields", "a list") }
        self.json = json
        id = try r.string("id")
        label = try r.string("label")
        labOnly = try r.flag("lab_only")
        signedBy = r.object.contains("signed_by") ? try r.choices("signed_by") : nil
        fields = try r.models("fields")
    }
}

public enum FieldType: String, Sendable {
    case text, number, date, time, datetime, choice, multi, checkbox, contact
}

public struct FormField: JSONModel, Identifiable {
    public let json: JSONValue
    /// Key in the state's fields, or in a sample's fields.
    public let id: String
    public let label: String
    public let type: FieldType
    /// The document order field it is prefilled from. nil: starts empty.
    public let source: String?
    public let options: [String]
    /// Instead of options: a path in the config, e.g. "lab.transported_by_options".
    public let optionsFrom: String?
    public let multiline: Bool
    public let readonly: Bool
    public let labOnly: Bool
    /// nil: as the section says. See signers.
    public let signedBy: [SignatureRole]?
    public let requiredForNew: Bool
    /// See CocPackage.blankFields.
    public let mayBeBlank: Bool

    public init(json: JSONValue, path: String) throws {
        let r = try ObjectReader(json, path)
        self.json = json
        id = try r.string("id")
        label = try r.string("label")
        type = try r.choice("type")
        source = try r.optionalString("source")
        options = try r.strings("options")
        optionsFrom = try r.optionalString("options_from")
        multiline = try r.flag("multiline")
        readonly = try r.flag("readonly")
        labOnly = try r.flag("lab_only")
        signedBy = r.object.contains("signed_by") ? try r.choices("signed_by") : nil
        requiredForNew = try r.flag("required_for_new")
        mayBeBlank = try r.flag("may_be_blank")
    }
}

/// A signature on the form.
public struct FormSignature: JSONModel, Identifiable {
    public let json: JSONValue
    public let role: SignatureRole
    /// Who signs, as the form calls them, e.g. "Sampler".
    public let label: String
    /// The section it is shown under. nil: after the last one.
    public let section: String?
    /// The order field with the signer's printed name.
    public let nameField: String?
    /// What the signer confirms.
    public let statement: String?

    public var id: SignatureRole { role }

    public init(json: JSONValue, path: String) throws {
        let r = try ObjectReader(json, path)
        self.json = json
        role = try r.choice("role")
        label = try r.string("label")
        section = try r.optionalString("section")
        nameField = try r.optionalString("name_field")
        statement = try r.optionalString("statement")
    }

    init(_ role: SignatureRole) {
        label = switch role {
        case .client: "Client"
        case .agent1: "Agent #1"
        case .agent2: "Agent #2"
        case .verifier1: "Verifier"
        case .verifier2: "Second Verifier"
        }
        self.role = role
        section = nil
        nameField = nil
        statement = nil
        json = .object(["role": .string(role.rawValue), "label": .string(label)])
    }
}

extension LocationConfig {
    /// The signatures on the form, in order.
    public var signatures: [FormSignature] { form.signatures ?? lab.requiredSignatures.map(FormSignature.init) }

    /// The order field with the signer's printed name.
    public func nameField(of role: SignatureRole) -> FormField? {
        guard let id = signatures.first(where: { $0.role == role })?.nameField else { return nil }
        return form.sections.flatMap(\.fields).first { $0.id == id }
    }

    /// The ones under a section, or for nil those that aren't under any.
    public func signatures(in section: FormSection?) -> [FormSignature] {
        signatures.filter { signature in
            form.sections.first { $0.id == signature.section }?.id == section?.id
        }
    }
}
