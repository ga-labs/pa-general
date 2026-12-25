import Foundation

extension CocPackage {
    /// Adds to the audit what was changed since `old`. Letters typed one after the other are one change: an entry that
    /// follows the last one within a minute, for the same field, is joined to it.
    public mutating func recordChanges(since old: CocPackage, at date: Date = Date()) {
        let at = timestamp(date)
        func json(_ text: String?) -> JSONValue { text.map(JSONValue.string) ?? .null }

        if state.contactId != old.state.contactId {
            state.audit.append(AuditEntry(at: at, .contactChosen, from: json(old.state.contactId), to: json(state.contactId)))
        }

        if state.fields != old.state.fields {
            let fields = (config?.form.sections ?? []).flatMap(\.fields)
            for id in Self.either(old.state.fields, state.fields) {
                let field = fields.first { $0.id == id }
                recordField(id, from: field.map(old.value) ?? old.state.fields[id], to: field.map(value) ?? state.fields[id], at: date)
            }
        }

        let before = Set(old.state.newSamples.map(\.localId)), after = Set(state.newSamples.map(\.localId))
        for sample in old.state.newSamples where !after.contains(sample.localId) {
            // added by accident, and nothing done with it
            if let last = state.audit.last, last.action == .sampleAdded, last.target == sample.localId {
                state.audit.removeLast()
            } else {
                state.audit.append(AuditEntry(at: at, .sampleRemoved, target: sample.localId, from: json(old.name(of: .new(sample.localId)))))
            }
        }
        for sample in state.newSamples where !before.contains(sample.localId) {
            state.audit.append(AuditEntry(at: at, .sampleAdded, target: sample.localId))
        }

        for id in state.samples.keys + old.state.samples.keys.filter({ !state.samples.contains($0) }) {
            let entry = state.samples[id], oldEntry = old.state.samples[id]
            guard entry != oldEntry else { continue }
            recordSample(.downloaded(id), id, since: old, at: date, fields: (oldEntry?.fields ?? [:], entry?.fields ?? [:]),
                         columns: entry?.requestedColumns ?? [])
        }
        for sample in state.newSamples {
            let oldSample = old.state.newSamples.first { $0.localId == sample.localId }
            guard sample != oldSample else { continue }
            recordSample(.new(sample.localId), sample.localId, since: old, at: date, fields: (oldSample?.fields ?? [:], sample.fields),
                         columns: sample.requestedColumns)
        }
    }

    private mutating func recordSample(_ id: SampleID, _ target: String, since old: CocPackage, at date: Date,
                                       fields: (EditedFields, EditedFields), columns: [String]) {
        for field in Self.either(fields.0, fields.1) {
            recordField(target, note: field, from: old.value(field, of: id), to: value(field, of: id), at: date)
        }
        for column in config?.assayColumns ?? [] {
            let isTicked = tick(column, of: id).isTicked
            guard isTicked != old.tick(column, of: id).isTicked else { continue }
            state.audit.append(AuditEntry(at: timestamp(date), isTicked ? .columnTicked : .columnUnticked, target: target,
                                          to: .array(columns.map(JSONValue.string)), note: column.key))
        }
    }

    private mutating func recordField(_ target: String, note: String? = nil, from: String?, to: String?, at date: Date) {
        guard from != to else { return }
        var from = from.map(JSONValue.string) ?? .null
        let to = to.map(JSONValue.string) ?? .null
        if let last = state.audit.last, last.action == .fieldChanged, last.target == target, last.note == note,
           let lastDate = CocCore.date(timestamp: last.at), date.timeIntervalSince(lastDate) < 60 {
            from = last.from ?? .null
            state.audit.removeLast()
            if from == to { return }  // typed and taken back
        }
        state.audit.append(AuditEntry(at: timestamp(date), .fieldChanged, target: target, from: from, to: to, note: note))
    }

    private static func either(_ a: EditedFields, _ b: EditedFields) -> [String] {
        b.fields + a.fields.filter { !b.isEdited($0) }
    }
}
