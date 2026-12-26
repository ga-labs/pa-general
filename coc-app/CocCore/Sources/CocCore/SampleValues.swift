// The samples of a COC as the app shows them: the ones downloaded with the order, then the ones added on the iPad.

public enum SampleID: Hashable, Identifiable, Sendable {
    case downloaded(String)
    /// By NewSample.localId.
    case new(String)

    public var id: Self { self }
}

/// An assay column of one sample.
public enum Tick: Equatable, Sendable {
    case empty
    case ticked
    /// Has its tests in QBench. Nothing is ever deleted there, so it can't be unticked.
    case inQBench
    /// Has only some of its tests in QBench, or another assay of the column. Ticking it adds what a tick creates.
    case partly(ticked: Bool)

    /// Ticked on the iPad, so Send creates tests for it.
    public var isTicked: Bool { self == .ticked || self == .partly(ticked: true) }
}

extension CocPackage {
    public var sampleIDs: [SampleID] {
        document.samples.map { .downloaded($0.id) } + state.newSamples.map { .new($0.localId) }
    }

    private func downloaded(_ id: SampleID) -> Sample? {
        guard case .downloaded(let id) = id else { return nil }
        return document.samples.first { $0.id == id }
    }

    private func newIndex(_ id: SampleID) -> Int? {
        guard case .new(let id) = id else { return nil }
        return state.newSamples.firstIndex { $0.localId == id }
    }

    // MARK: fields

    /// The value to show for a sample field: the edited one, or else the downloaded one.
    public func value(_ field: String, of id: SampleID) -> String? {
        let edited: EditedFields?
        switch id {
        case .downloaded(let id): edited = state.samples[id]?.fields
        case .new: edited = newIndex(id).map { state.newSamples[$0].fields }
        }
        if let edited, edited.isEdited(field) { return edited[field] }
        return downloaded(id)?[field]
    }

    /// As `set(_:to:)` for an order field: the downloaded value put back counts as not edited.
    public mutating func set(_ field: String, of id: SampleID, to value: String?) {
        let value = value == "" ? nil : value
        func change(_ fields: inout EditedFields, original: String?) {
            if value == original { fields.undo(field) } else { fields.set(field, to: value) }
        }
        if let index = newIndex(id) {
            change(&state.newSamples[index].fields, original: nil)
        } else if let sample = downloaded(id) {
            var entry = state.samples[sample.id] ?? SampleEntry(requestedColumns: complete(sample))
            change(&entry.fields, original: sample[field])
            keep(entry, for: sample)
        }
    }

    // MARK: ticks

    public func tick(_ column: AssayColumn, of id: SampleID) -> Tick {
        if let index = newIndex(id) { return state.newSamples[index].requestedColumns.contains(column.key) ? .ticked : .empty }
        guard let sample = downloaded(id) else { return .empty }
        let isTicked = state.samples[sample.id]?.requestedColumns.contains(column.key) ?? false
        guard sample.requestedColumns.contains(column.key) else { return isTicked ? .ticked : .empty }
        return column.createAssayIds.isEmpty || isComplete(column, sample) ? .inQBench : .partly(ticked: isTicked)
    }

    /// What `requested_columns` is or would be for the sample.
    func requestedColumns(of id: SampleID) -> [String] {
        if let index = newIndex(id) { return state.newSamples[index].requestedColumns }
        guard let sample = downloaded(id) else { return [] }
        return state.samples[sample.id]?.requestedColumns ?? complete(sample)
    }

    /// Does nothing to a column that is in QBench, or that the config has no tests for.
    public mutating func setTicked(_ isTicked: Bool, _ column: AssayColumn, of id: SampleID) {
        guard let columns = config?.assayColumns, !column.createAssayIds.isEmpty, tick(column, of: id) != .inQBench else { return }
        func change(_ ticked: inout [String]) {
            ticked.removeAll { $0 == column.key }
            if isTicked { ticked.append(column.key) }
            let order = columns.map(\.key)
            ticked.sort { (order.firstIndex(of: $0) ?? .max) < (order.firstIndex(of: $1) ?? .max) }
        }
        if let index = newIndex(id) {
            change(&state.newSamples[index].requestedColumns)
        } else if let sample = downloaded(id) {
            var entry = state.samples[sample.id] ?? SampleEntry(requestedColumns: complete(sample))
            change(&entry.requestedColumns)
            keep(entry, for: sample)
        }
    }

    /// For every sample at once. Ticking leaves out samples that already have some tests of the column: adding the
    /// rest to those is a choice for each.
    public mutating func setTickedForAll(_ isTicked: Bool, _ column: AssayColumn) {
        for id in sampleIDs where isTicked ? tick(column, of: id) == .empty : tick(column, of: id).isTicked {
            setTicked(isTicked, column, of: id)
        }
    }

    /// Short names of the tests in QBench that a sample has of a column.
    public func tests(_ column: AssayColumn, of id: SampleID) -> [String] {
        (downloaded(id)?.tests ?? []).filter { column.assayIds.contains($0.assayId) }.map { $0.abbreviation ?? $0.assayId }
    }

    private func isComplete(_ column: AssayColumn, _ sample: Sample) -> Bool {
        let assays = Set(sample.tests.map(\.assayId))
        return !column.createAssayIds.isEmpty && column.createAssayIds.allSatisfy(assays.contains)
    }

    /// What a sample's requested_columns start from. Not every downloaded column: Send creates whatever is missing
    /// from the columns listed, so correcting a weight would add tests to one that is only partly there.
    private func complete(_ sample: Sample) -> [String] {
        (config?.assayColumns ?? []).filter { sample.requestedColumns.contains($0.key) && isComplete($0, sample) }.map(\.key)
    }

    /// A sample with everything put back counts as not edited.
    private mutating func keep(_ entry: SampleEntry, for sample: Sample) {
        let isEdited = !entry.fields.isEmpty || Set(entry.requestedColumns) != Set(complete(sample))
        state.samples[sample.id] = isEdited ? entry : nil
    }

    // MARK: new samples

    @discardableResult
    public mutating func addSample() -> SampleID {
        let sample = NewSample()
        state.newSamples.append(sample)
        return .new(sample.localId)
    }

    /// Only one added here that Send hasn't created in QBench.
    public func canRemove(_ id: SampleID) -> Bool {
        guard let index = newIndex(id) else { return false }
        return !sync.newSampleIds.contains(state.newSamples[index].localId)
    }

    public mutating func removeSample(_ id: SampleID) {
        if canRemove(id), let index = newIndex(id) { state.newSamples.remove(at: index) }
    }

    /// Added, but nothing filled in or ticked.
    public func isBlank(_ id: SampleID) -> Bool {
        newIndex(id).map { state.newSamples[$0].fields.isEmpty && state.newSamples[$0].requestedColumns.isEmpty } ?? false
    }

    public func isRequired(_ field: FormField, of id: SampleID) -> Bool {
        guard case .new = id else { return false }
        return field.requiredForNew || field.id == config?.writeback.newSampleKey
    }

    // MARK: what to show

    /// The sample's name by the config's template for a new sample's description, e.g. "{sample_name}".
    public func name(of id: SampleID) -> String? {
        let template = config?.writeback.newSample["description"] ?? ""
        let name = WritebackValue.fill(template) { value($0, of: id)?.trimmed ?? "" }?.trimmed
        return name?.isEmpty == false ? name : nil
    }

    /// Its QBench id and the tag it is known by, e.g. "TST9001 · 1A4000000000000000009001".
    public func ids(of id: SampleID) -> String {
        let tag = config.flatMap { value($0.writeback.newSampleKey, of: id)?.trimmed }
        return [downloaded(id).map { $0.displayId ?? $0.id }, tag].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// What Send would refuse, by field id: a required field left empty, a number that isn't one, or a new sample with
    /// a tag that is taken. (Send recognizes samples by their tag, and would take it for the other one.)
    public func problems(of id: SampleID) -> OrderedMap<SampleProblem> {
        var problems = OrderedMap<SampleProblem>()
        guard let config else { return problems }
        for field in config.form.sampleFields where !field.readonly {
            let text = value(field.id, of: id)?.trimmed ?? ""
            if text.isEmpty {
                if isRequired(field, of: id) { problems[field.id] = .missing }
            } else if config.writeback.sample[field.id]?.type == .number, !WritebackValue.isNumber(text) {
                problems[field.id] = .notANumber
            }
        }
        let key = config.writeback.newSampleKey
        if case .new = id, let tag = value(key, of: id)?.trimmed, !tag.isEmpty,
           let other = sampleIDs.first(where: { other in
               other != id && [value(key, of: other), downloaded(other)?[key]].contains { $0?.trimmed == tag }
           }) {
            problems[key] = .taken(by: name(of: other) ?? ids(of: other))
        }
        return problems
    }
}

public enum SampleProblem: Equatable, Sendable {
    case missing
    case notANumber
    case taken(by: String)
}
