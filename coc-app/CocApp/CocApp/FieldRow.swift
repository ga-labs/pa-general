import CocCore
import SwiftUI

extension FieldType {
    var isTyped: Bool { self == .text || self == .number }
}

/// A field's label with the control for its type. The value is always text.
struct FieldRow: View {
    let field: FormField
    let options: [String]
    let isEditable: Bool
    @Binding var value: String?
    /// What has the keyboard: the field's id, or `focus` where the same field is there more than once.
    var typing: FocusState<String?>.Binding
    /// Return was pressed.
    let next: () -> Void
    /// In place of the field's label.
    var title: String?
    var focus: String?
    var problem: SampleProblem?
    /// Set when it was signed: asks whether to change it.
    var ask: (() -> Void)?

    private var label: String { title ?? field.label }

    var body: some View {
        if !isEditable {
            LabeledContent(label, value: field.type.display(value))
        } else if let ask {
            LockedRow(label: label, value: field.type.display(value), ask: ask)
        } else {
            switch field.type {
            case .text where field.multiline: multiline
            case .text, .number, .contact: typed
            case .date, .time, .datetime: LabeledContent(label) { DateControl(field: field, value: $value) }
            case .choice: choice
            case .multi: multi
            case .checkbox:
                Toggle(label, isOn: Binding { FormValue.isTicked(value) } set: { value = FormValue.ticked($0) })
            }
        }
    }

    private var text: Binding<String> { Binding { value ?? "" } set: { value = $0 } }

    private var message: String? {
        if case .taken(let other) = problem { return "Already used by \(other)" }
        return field.type == .number && !FormValue.isNumber(value) ? "This must be a number" : nil
    }

    private var typed: some View {
        LabeledContent(label) {
            HStack {
                // on the same line: below it, the keyboard could hide it
                if let message { Text(message).font(.footnote).foregroundStyle(.red) }
                TextField(problem == .missing ? "Required" : "Not set", text: text)
                    .multilineTextAlignment(.trailing)
                    // not .decimalPad: on an iPad that covers the fields around it and has no "next"
                    .keyboardType(field.type == .number ? .numbersAndPunctuation : .default)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()  // names and serial numbers
                    .submitLabel(.next)
                    .onSubmit(next)
                    .focused(typing, equals: focus ?? field.id)
                    // the first tap goes to the row, which puts the cursor at the end. The field itself would put it at
                    // the start of the text when tapped left of it; from then on a tap can move it
                    .allowsHitTesting(typing.wrappedValue == focus ?? field.id)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { typing.wrappedValue = focus ?? field.id }  // the label too
    }

    private var multiline: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
            TextField("Not set", text: text, axis: .vertical)
                .lineLimit(3...)
                .focused(typing, equals: focus ?? field.id)
                .accessibilityLabel(label)
        }
        .contentShape(Rectangle())
        .onTapGesture { typing.wrappedValue = focus ?? field.id }
    }

    private var choice: some View {
        Picker(label, selection: $value) {
            Text("Not set").tag(String?.none)
            ForEach(options, id: \.self) { Text($0).tag(Optional($0)) }
            // what QBench had, when it isn't one of the options
            if let value, !options.contains(value) { Text(value).tag(Optional(value)) }
        }
    }

    private var multi: some View {
        Menu {
            let chosen = FormValue.items(value)
            ForEach(options + chosen.filter { !options.contains($0) }, id: \.self) { item in
                Toggle(item, isOn: Binding { chosen.contains(item) } set: { _ in value = FormValue.toggle(item, in: value) })
            }
        } label: {
            LabeledContent(label) { Text(field.type.display(value)).foregroundStyle(.tint) }
                .contentShape(Rectangle())  // the whole row opens it
        }
        .foregroundStyle(.primary)
        .menuActionDismissBehavior(.disabled)
    }
}

/// Empty until "Today" or "Now" is tapped; then a picker, and a button to empty it again.
private struct DateControl: View {
    let field: FormField
    @Binding var value: String?

    var body: some View {
        HStack(spacing: 12) {
            if let value, let date = field.type.date(from: value) {
                DatePicker("", selection: Binding { date } set: { self.value = field.type.text(from: $0) },
                           displayedComponents: components)
                    .labelsHidden()
                    .environment(\.timeZone, .gmt)  // see FieldType.date(from:)
                Button("Clear", systemImage: "xmark.circle.fill") { self.value = nil }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
            } else {
                // filled in some other way in QBench: shown as it is
                if let value { Text(value) }
                Button(field.type == .date ? "Today" : "Now") { value = field.type.now() }
            }
        }
        .buttonStyle(.borderless)  // each button by itself, not the whole row
    }

    private var components: DatePickerComponents {
        switch field.type {
        case .date: .date
        case .time: .hourAndMinute
        default: [.date, .hourAndMinute]
        }
    }
}

extension FieldType {
    /// A value to read, not edit.
    func display(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return self == .checkbox ? "No" : "Not set" }
        guard let date = date(from: value) else { return value }
        return date.formatted(Date.FormatStyle(date: self == .time ? .omitted : .abbreviated,
                                               time: self == .date ? .omitted : .shortened, timeZone: .gmt))
    }
}
