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

    public init(json: JSONValue, path: String) throws {
        let r = try ObjectReader(json, path)
        for key in ["sections", "sample_fields"] where !r.object.contains(key) { throw r.wrong(key, "a list") }
        self.json = json
        sections = try r.models("sections")
        sampleFields = try r.models("sample_fields")
    }
}

public struct FormSection: JSONModel, Identifiable {
    public let json: JSONValue
    public let id: String
    public let label: String
    /// Filled in by the lab, not the client or driver.
    public let labOnly: Bool
    public let fields: [FormField]

    public init(json: JSONValue, path: String) throws {
        let r = try ObjectReader(json, path)
        guard r.object.contains("fields") else { throw r.wrong("fields", "a list") }
        self.json = json
        id = try r.string("id")
        label = try r.string("label")
        labOnly = try r.flag("lab_only")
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
    public let requiredForNew: Bool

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
        requiredForNew = try r.flag("required_for_new")
    }
}
