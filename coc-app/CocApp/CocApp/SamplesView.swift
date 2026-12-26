import CocCore
import SwiftUI

/// Every sample of a COC: the tests to tick, or one field to fill in down the list.
struct SamplesView: View {
    @Binding var package: CocPackage
    let config: LocationConfig
    let editor: CocEditor
    @State private var showsTests = true
    /// The id of the field to fill in down the list.
    @State private var chosenField: String?
    @State private var opened: SampleID?
    @State private var asked: [SignatureRole]?
    @FocusState private var typing: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Show", selection: $showsTests) {
                    Text("Tests").tag(true)
                    Text("Details").tag(false)
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
                if !showsTests, let field {
                    Picker("Detail", selection: Binding { field.id } set: { chosenField = $0 }) {
                        ForEach(fields) { Text($0.label).tag($0.id) }
                    }
                }
                Spacer()
                Text(package.sampleIDs.sampleCount).foregroundStyle(.secondary)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            Divider()
            if package.sampleIDs.isEmpty {
                ContentUnavailableView("No samples", systemImage: "testtube.2")
            } else if !showsTests, let field {
                list(field)
            } else {
                TickGrid(package: $package, columns: config.assayColumns, open: { opened = $0 }, ask: ask)
            }
        }
        .navigationTitle("Samples")
        .navigationBarTitleDisplayMode(.inline)
        .showsSaveProblem(of: editor)
        .asksToUnlock($asked, in: editor)
        .toolbar {
            if package.isEditable {
                Button("Add a sample", systemImage: "plus") {
                    if let ask { ask() } else { opened = package.addSample() }
                }
            }
        }
        .sheet(item: $opened, onDismiss: removeBlank) { SampleView(package: $package, config: config, editor: editor, id: $0) }
    }

    /// Set when the ticks and the list of samples were signed: asks whether to change them.
    private var ask: (() -> Void)? { ask(CocPackage.sampleSigners) }

    private func ask(_ signers: [SignatureRole]) -> (() -> Void)? {
        let locks = editor.locks(signers)
        return locks.isEmpty ? nil : { asked = locks }
    }

    private var fields: [FormField] { config.form.sampleFields.filter { !$0.readonly } }

    /// To begin with a number: weights are what gets filled in for every sample.
    private var field: FormField? {
        fields.first { $0.id == chosenField } ?? fields.first { $0.type == .number } ?? fields.first
    }

    private func list(_ field: FormField) -> some View {
        List(package.sampleIDs) { id in
            FieldRow(field: field, options: config.options(field), isEditable: package.isEditable,
                     value: Binding { package.value(field.id, of: id) } set: { package.set(field.id, of: id, to: $0) },
                     typing: $typing, next: { typing = next(after: id) },
                     title: package.longTitle(of: id), focus: id.focus, problem: package.problems(of: id)[field.id],
                     ask: ask(field.signers()))
                .listRowBackground(field.labOnly ? Color.labOnly : nil)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func next(after id: SampleID) -> String? {
        let ids = package.sampleIDs
        guard let index = ids.firstIndex(of: id), index + 1 < ids.count else { return nil }
        return ids[index + 1].focus
    }

    /// One that was added by accident.
    private func removeBlank() {
        for id in package.sampleIDs where package.isBlank(id) { package.removeSample(id) }
    }
}

/// Samples down, assay columns across.
private struct TickGrid: View {
    @Binding var package: CocPackage
    let columns: [AssayColumn]
    let open: (SampleID) -> Void
    /// Set when the ticks were signed: asks whether to change them.
    let ask: (() -> Void)?

    var body: some View {
        GeometryReader { geometry in
            // in a narrow window beside another app there is no room for ticks: tap a sample instead
            let width = (geometry.size.width - 220) / CGFloat(max(columns.count, 1))
            let columnWidth = width < 44 ? nil : min(width, 84)
            ScrollView {
                LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
                    Section {
                        ForEach(Array(package.sampleIDs.enumerated()), id: \.element) { index, id in
                            row(id, columnWidth).background(index.isMultiple(of: 2) ? Color.clear : Color(.secondarySystemBackground))
                        }
                    } header: {
                        header(columnWidth)
                    } footer: {
                        Text("Gray ticks are tests already in QBench. They can't be removed here.")
                            .font(.footnote).foregroundStyle(.secondary).padding()
                    }
                }
            }
        }
    }

    private func header(_ width: CGFloat?) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("Sample").font(.footnote.bold()).frame(maxWidth: .infinity, alignment: .leading).padding(.leading)
                if let width {
                    ForEach(columns, id: \.key) { column in
                        Menu {
                            Button("Tick for all samples") { change { package.setTickedForAll(true, column) } }
                            Button("Untick for all samples") { change { package.setTickedForAll(false, column) } }
                        } label: {
                            Text(column.label)
                                .font(.caption2.bold())
                                .minimumScaleFactor(0.6)
                                .lineLimit(3)
                                .multilineTextAlignment(.center)
                                .frame(width: width - 4, height: 44)
                                .frame(width: width)
                        }
                        .foregroundStyle(.primary)
                        .disabled(!package.isEditable || column.createAssayIds.isEmpty)
                    }
                }
            }
            Divider()
        }
        .background(.bar)
    }

    private func row(_ id: SampleID, _ width: CGFloat?) -> some View {
        HStack(spacing: 0) {
            Button { open(id) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(package.title(of: id)).lineLimit(2).multilineTextAlignment(.leading)
                    Text(package.ids(of: id)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    if !package.problems(of: id).isEmpty { Text("To finish").font(.caption).foregroundStyle(.red) }
                }
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                .padding(.leading)
                .contentShape(Rectangle())
            }
            .foregroundStyle(.primary)
            if let width {
                ForEach(columns, id: \.key) { column in cell(column, id).frame(width: width) }
            }
        }
    }

    private func change(_ edit: () -> Void) {
        if let ask { ask() } else { edit() }
    }

    private func cell(_ column: AssayColumn, _ id: SampleID) -> some View {
        let tick = package.tick(column, of: id)
        return Button { change { package.setTicked(!tick.isTicked, column, of: id) } } label: {
            VStack(spacing: 0) {
                Image(systemName: tick.symbol).font(.title2).foregroundStyle(tick.isTicked ? Color.accentColor : .secondary)
                if case .partly = tick {
                    Text(package.tests(column, of: id).joined(separator: " ")).font(.caption2).lineLimit(1).foregroundStyle(Color.secondary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .contentShape(Rectangle())
        }
        .disabled(!package.isEditable || tick == .inQBench || column.createAssayIds.isEmpty)
        .accessibilityLabel("\(column.label), \(package.title(of: id))")
        .accessibilityValue(tick.spoken)
    }
}

extension Tick {
    var symbol: String {
        switch self {
        case .empty: "square"
        case .ticked, .inQBench, .partly(ticked: true): "checkmark.square.fill"
        case .partly(ticked: false): "minus.square.fill"
        }
    }

    var spoken: String {
        switch self {
        case .empty: "Not ticked"
        case .ticked: "Ticked"
        case .inQBench: "Already in QBench"
        case .partly(let isTicked): isTicked ? "Partly in QBench, the rest ticked" : "Partly in QBench"
        }
    }
}

extension CocPackage {
    func title(of id: SampleID) -> String {
        if let name = name(of: id) { return name }
        if case .new = id { return "New sample" }
        return "No name"
    }

    /// With its QBench id: several samples can have the same name.
    func longTitle(of id: SampleID) -> String {
        guard case .downloaded(let sampleId) = id else { return title(of: id) }
        return "\(title(of: id)) · \(document.samples.first { $0.id == sampleId }?.displayId ?? sampleId)"
    }
}

extension SampleID {
    var focus: String {
        switch self {
        case .downloaded(let id): "downloaded \(id)"
        case .new(let id): "new \(id)"
        }
    }
}
