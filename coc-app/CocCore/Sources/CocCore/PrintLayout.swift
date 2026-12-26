/// How the PDF is laid out: rows of fields and signatures, as on the lab's paper form.
public struct PrintLayout: JSONModel {
    public struct Section: JSONModel {
        public let json: JSONValue
        public let label: String?
        public let rows: [[PrintItem]]

        public init(json: JSONValue, path: String) throws {
            let r = try ObjectReader(json, path)
            guard let lists = r.object["rows"]?.array else { throw r.wrong("rows", "a list") }
            self.json = json
            label = try r.optionalString("label")
            rows = try lists.enumerated().map { row, value in
                guard let items = value.array else { throw r.wrong("rows", "a list of lists") }
                return try items.enumerated().map { try PrintItem(json: $1, path: "\(path).rows[\(row)][\($0)]") }
            }
        }
    }

    public let json: JSONValue
    public let footer: String?
    public let sections: [Section]

    public init(json: JSONValue, path: String) throws {
        let r = try ObjectReader(json, path)
        guard r.object.contains("sections") else { throw r.wrong("sections", "a list") }
        self.json = json
        footer = try r.optionalString("footer")
        sections = try r.models("sections")
    }
}

/// One thing in a row of the PDF.
public struct PrintItem: JSONModel {
    public enum Content: Equatable, Sendable {
        case field(String)
        case signature(SignatureRole)
        case show(Shown)
        /// What this signer confirms.
        case statement(SignatureRole)
        case text(String)
    }

    /// Something from the document.
    public enum Shown: String, Sendable {
        case customerName = "customer_name"
        case customerLicense = "customer_license"
        case customerAddress = "customer_address"
        case customerPhone = "customer_phone"
        case terms
    }

    public let json: JSONValue
    public let content: Content
    /// Instead of the form's own label. "": none.
    public let label: String?
    /// Share of the row.
    public let width: Double

    public init(json: JSONValue, path: String) throws {
        let r = try ObjectReader(json, path)
        self.json = json
        if let id = try r.optionalString("field") {
            content = .field(id)
        } else if r.object.contains("signature") {
            content = .signature(try r.choice("signature"))
        } else if r.object.contains("show") {
            content = .show(try r.choice("show"))
        } else if r.object.contains("statement") {
            content = .statement(try r.choice("statement"))
        } else {
            content = .text(try r.string("text"))
        }
        label = try r.optionalString("label")
        width = if case .number(let number)? = r.object["width"] { max(number.double, 0.1) } else { 1 }
    }
}
