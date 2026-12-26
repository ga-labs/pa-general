import CryptoKit
import Foundation

// What a signature covers, and the hashes that show whether it was changed afterwards. The rules are in
// coc-schema.json (Signature.section_hash, CocState.document_hash); tools/coc_hash.py computes the same.

extension JSONValue {
    /// One spelling for equal values: no whitespace, keys sorted by code point.
    var canonicalData: Data { sorted.data() }

    private var sorted: JSONValue {
        switch self {
        case .array(let items): return .array(items.map(\.sorted))
        case .object(let object):
            var out = JSONObject()
            // not String's own order, which goes by characters
            for key in object.keys.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) { out[key] = object[key]!.sorted }
            return .object(out)
        default: return self
        }
    }

    var sha256: String { SHA256.hash(data: canonicalData).map { String(format: "%02x", $0) }.joined() }
}

extension FormField {
    /// Whose signatures lock the field. `section`: the one an order field is in.
    public func signers(in section: FormSection? = nil) -> [SignatureRole] {
        if let own = signedBy ?? section?.signedBy { return own }
        return labOnly || section?.labOnly == true ? [.verifier1, .verifier2] : [.client]
    }
}

extension CocPackage {
    /// Whose signatures lock the ticks and the list of samples.
    public static let sampleSigners: [SignatureRole] = [.client]

    /// The values a role's signature locks: when an edit changes them, that signature no longer holds.
    /// nil without a config, which says what they are.
    public func attested(by role: SignatureRole) -> JSONObject? {
        guard let config else { return nil }
        let isClient = role == .client

        var fields = JSONObject()
        for section in config.form.sections {
            for field in section.fields where field.signers(in: section).contains(role) {
                fields.keep(field.id, field.type == .contact ? state.contactId : value(field))
            }
        }

        let locked = config.form.sampleFields.filter { $0.signers().contains(role) }.map(\.id)
        var samples = JSONObject(), newSamples = JSONObject()
        for id in sampleIDs {
            var values = JSONObject()
            for field in locked { values.keep(field, value(field, of: id)) }
            guard isClient || !values.isEmpty else { continue }
            var sample: JSONObject = ["fields": .object(values)]
            if isClient {
                let columns = Set(requestedColumns(of: id)).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
                sample["columns"] = .array(columns.map(JSONValue.string))
            }
            switch id {
            case .downloaded(let id): samples[id] = .object(sample)
            case .new(let id): newSamples[id] = .object(sample)
            }
        }
        return ["fields": .object(fields), "samples": .object(samples), "new_samples": .object(newSamples)]
    }

    /// `section_hash`. nil without a config.
    public func sectionHash(of signature: Signature, by role: SignatureRole) -> String? {
        guard var content = attested(by: role), var signer = signature.json.object else { return nil }
        signer["section_hash"] = nil
        content["package_id"] = .string(packageId)
        content["role"] = .string(role.rawValue)
        content["signature"] = .object(signer)
        if role == .client { content["document"] = document.json }
        return JSONValue.object(content).sha256
    }

    /// A signature for the COC as it is now. nil without a config.
    public func signature(by role: SignatureRole, name: String, imagePNG: String, at date: Date = Date(),
                          in timeZone: TimeZone = .current) -> Signature? {
        func signature(_ hash: String) -> Signature {
            Signature(name: name, imagePNG: imagePNG, signedAt: timestamp(date),
                      tzOffsetMin: -timeZone.secondsFromGMT(for: date) / 60, sectionHash: hash)
        }
        return sectionHash(of: signature(""), by: role).map(signature)
    }

    /// The signatures that no longer hold when this package becomes `edited`.
    public func signaturesVoided(by edited: CocPackage) -> [SignatureRole] {
        SignatureRole.allCases.filter {
            state.signatures.contains($0.rawValue) && attested(by: $0) != edited.attested(by: $0)
        }
    }

    /// Takes the signatures off; whoever signed has to sign again.
    public mutating func void(_ roles: [SignatureRole], at date: Date = Date()) {
        for role in roles {
            guard let signature = state.signatures[role.rawValue] else { continue }
            state.signatures[role.rawValue] = nil
            state.audit.append(AuditEntry(at: timestamp(date), .signatureVoided, target: role.rawValue, from: .string(signature.name)))
        }
    }

    /// Signs for what is filled in now. The name also goes into the form's field for it.
    public mutating func sign(_ role: SignatureRole, name: String, imagePNG: String, at date: Date = Date(),
                              in timeZone: TimeZone = .current) {
        guard let config else { return }
        let name = name.trimmed
        if let field = config.nameField(of: role), value(field)?.trimmed != name {
            let old = self
            set(field, to: name)
            recordChanges(since: old, at: date)
        }
        state.signatures[role.rawValue] = signature(by: role, name: name, imagePNG: imagePNG, at: date, in: timeZone)
        state.audit.append(AuditEntry(at: timestamp(date), .signed, target: role.rawValue, to: .string(name)))
    }

    /// `document_hash`: the whole package, except what Send adds to it.
    public var currentDocumentHash: String {
        guard var package = json.object, var state = package["state"]?.object else { return "" }
        package["sync"] = nil
        state["document_hash"] = nil
        package["state"] = .object(state)
        return JSONValue.object(package).sha256
    }

    /// The signatures that don't match what is filled in now, or can't be checked, by role.
    public var brokenSignatures: [String] {
        state.signatures.filter { key, signature in
            guard let role = SignatureRole(rawValue: key) else { return true }
            return sectionHash(of: signature, by: role) != signature.sectionHash
        }.map(\.key)
    }

    public var wasChangedAfterFinalizing: Bool { state.status == .finalized && state.documentHash != currentDocumentHash }
}

private extension JSONObject {
    /// Empty values are left out.
    mutating func keep(_ key: String, _ text: String?) {
        if let text, !text.isEmpty { self[key] = .string(text) }
    }
}
