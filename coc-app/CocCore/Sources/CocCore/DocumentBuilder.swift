/// `build_document` in coc_build.py: turns QBench's answers into the document the app works from.
public enum DocumentBuilder {
    /// `order` is the v1 order, `customer` the v2 customer and `contacts` its contacts, as the relay returns them.
    /// Warnings are for whoever looks after the config; they never stop a download.
    public static func build(order: JSONValue, customer: JSONValue?, contacts: [JSONValue], config: LocationConfig,
                             generatedAt: String = timestamp()) throws -> (document: CocDocument, warnings: [String]) {
        var warnings: [String] = []
        var columnOf: [String: String] = [:]
        for column in config.assayColumns {
            for id in column.assayIds {
                if let other = columnOf[id] {
                    warnings.append("config: assay \(id) is in both '\(other)' and '\(column.key)'")
                } else {
                    columnOf[id] = column.key
                }
            }
        }

        let customer = customer.flatMap { $0.isTruthy ? $0 : nil }
        let orderCustomerId = order["customer_account_id"] ?? .null
        if let customer {
            let id = customer["id"] ?? .null
            if id.pythonText != orderCustomerId.pythonText {
                warnings.append("customer \(id.pythonText) does not match the order's customer \(orderCustomerId.pythonText)")
            }
        } else {
            warnings.append("no customer record: company name, CCC number and address will be empty")
        }

        var unmapped: [String: String] = [:]
        let samples = try list(order, "samples", "order").enumerated().map { index, sample in
            try buildSample(sample, path: "order.samples[\(index)]", config: config, columnOf: columnOf, unmapped: &unmapped)
        }
        for (id, title) in unmapped.sorted(by: { precedes($0.key, $1.key) }) {
            warnings.append("assay \(id) (\(title)) is on this order but in no form column")
        }

        var documentOrder: JSONObject = [
            "id": try id(order, "order"),
            "display_id": textOrNull(order["custom_formatted_id"]),
        ]
        for (field, source) in config.orderFields { documentOrder[field] = textOrNull(order[source]) }
        documentOrder["customer"] = .object([
            "id": textOrNull(either(customer?["id"], or: orderCustomerId)),
            "name": .string(customer?["customer_name"]?.text ?? ""),
            "license_number": textOrNull(customer?["license_number"]),
            "phone": textOrNull(customer?["phone"]),
            "address_lines": .array(addressLines(customer?["address"]).map(JSONValue.string)),
            "contacts": .array(buildContacts(contacts)),
        ])

        let document: JSONObject = [
            "schema_version": .string(CocDocument.schemaVersion),
            "kind": .string(CocDocument.kind),
            "generated_at": .string(generatedAt),
            "source": .object([
                "builder": .string("CocCore"),
                "location": .string(config.location),
                "kvstore_id": config.json["kvstore_id"] ?? .null,
                "order_api": .string("v1"),
                "customer_api": .string("v2"),
                "order_last_updated": textOrNull(order["last_updated"]),
            ]),
            "lab": config.lab.json,
            "assay_columns": .array(config.assayColumns.map(\.json)),
            "order": .object(documentOrder),
            "samples": .array(samples),
        ]
        return (try CocDocument(json: .object(document)), warnings)
    }

    private static func buildSample(_ sample: JSONValue, path: String, config: LocationConfig, columnOf: [String: String],
                                    unmapped: inout [String: String]) throws -> JSONValue {
        var tests: [JSONValue] = []
        var requested: Set<String> = []
        for test in try list(sample, "tests", path) {
            let assay = test["assay"]
            let assayId = (test["assay_id"] ?? assay?["id"] ?? .null).pythonText
            tests.append(.object(["assay_id": .string(assayId), "abbreviation": textOrNull(assay?["abbreviation"])]))
            if let column = columnOf[assayId] {
                requested.insert(column)
            } else {
                let title = either(assay?["title"], or: either(assay?["abbreviation"], or: .string("?")))
                unmapped[assayId] = title?.pythonText
            }
        }
        var out: JSONObject = ["id": try id(sample, path), "display_id": textOrNull(sample["custom_formatted_id"])]
        for (field, source) in config.sampleFields { out[field] = textOrNull(sample[source]) }
        // the form's column order, whatever order the tests are in
        out["requested_columns"] = .array(config.assayColumns.map(\.key).filter(requested.contains).map(JSONValue.string))
        out["tests"] = .array(tests)
        return .object(out)
    }

    /// Every contact, sorted by last then first name.
    private static func buildContacts(_ contacts: [JSONValue]) -> [JSONValue] {
        struct Entry {
            let position: Int
            let last: String
            let first: String
            let json: JSONValue
        }
        let entries = contacts.enumerated().compactMap { position, contact -> Entry? in
            guard let id = contact["id"], id != .null else { return nil }
            let first = contact["first_name"]?.text, last = contact["last_name"]?.text
            return Entry(position: position, last: (last ?? "").lowercased(), first: (first ?? "").lowercased(), json: .object([
                "id": .string(id.pythonText),
                "first_name": textOrNull(contact["first_name"]),
                "last_name": textOrNull(contact["last_name"]),
                "phone": textOrNull(either(contact["phone"], or: contact["mobile"])),
                "email": textOrNull(contact["email_address"]),
            ]))
        }
        return entries.sorted { a, b in
            if precedes(a.last, b.last) { return true }
            if precedes(b.last, a.last) { return false }
            if precedes(a.first, b.first) { return true }
            if precedes(b.first, a.first) { return false }
            return a.position < b.position  // same name: QBench's order (Swift's sort doesn't promise to keep it)
        }.map(\.json)
    }

    /// Splits on code points: "\r\n" is a single Character in Swift, so splitting the String would miss it.
    private static func addressLines(_ address: JSONValue?) -> [String] {
        (address?.string ?? "").unicodeScalars.split(separator: "\n").map { String($0).trimmed }.filter { !$0.isEmpty }
    }

    // MARK: small helpers, after Python's behavior

    private static func textOrNull(_ value: JSONValue?) -> JSONValue { value?.text.map(JSONValue.string) ?? .null }

    /// `a or b`: b when there is nothing in a, even if b is empty too.
    private static func either(_ a: JSONValue?, or b: JSONValue?) -> JSONValue? { a?.isTruthy == true ? a : b }

    /// Python's order for text: by code point (which is also the order of the UTF-8 bytes).
    private static func precedes(_ a: String, _ b: String) -> Bool { a.utf8.lexicographicallyPrecedes(b.utf8) }

    private static func id(_ object: JSONValue, _ path: String) throws -> JSONValue {
        guard let id = object["id"], id != .null else { throw ModelError(path: "\(path).id", message: "missing") }
        return .string(id.pythonText)
    }

    /// Absent or null counts as empty.
    private static func list(_ object: JSONValue, _ key: String, _ path: String) throws -> [JSONValue] {
        guard let value = object[key], value != .null else { return [] }
        guard let items = value.array else {
            throw ModelError(path: "\(path).\(key)", message: "expected a list, got \(value.typeName)")
        }
        return items
    }
}
