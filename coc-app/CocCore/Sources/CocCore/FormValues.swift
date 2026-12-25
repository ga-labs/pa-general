import Foundation

// What the form shows and keeps. Values are text whatever the field's type: see FormField in coc-schema.json.

extension CocPackage {
    /// The value the field was downloaded with.
    public func original(_ field: FormField) -> String? { field.source.flatMap { document.order[$0] } }

    /// The value to show: the edited one, or else the downloaded one.
    public func value(_ field: FormField) -> String? {
        state.fields.isEdited(field.id) ? state.fields[field.id] : original(field)
    }

    /// Empty text clears the field. The downloaded value put back counts as not edited, so Send leaves it alone.
    public mutating func set(_ field: FormField, to value: String?) {
        let value = value == "" ? nil : value
        if value == original(field) {
            state.fields.undo(field.id)
        } else {
            state.fields.set(field.id, to: value)
        }
    }

    /// nil: none chosen.
    public var chosenContact: Contact? {
        guard let id = state.contactId, !id.isEmpty else { return nil }
        return document.order.customer.contacts.first { $0.id == id }
    }

    /// The contact the order already had in QBench: the one that would change nothing if it were chosen.
    /// nil when it had none, or one that isn't among the customer's contacts.
    public var downloadedContact: Contact? {
        guard let config else { return nil }
        let had = config.writeback.contact.map { attribute, spec in
            (attribute, document.order[config.orderFields.first { $0.value == spec.field }?.key ?? spec.field])
        }
        guard had.contains(where: { $1 != nil }) else { return nil }
        return document.order.customer.contacts.first { contact in had.allSatisfy { contact[$0] == $1 } }
    }
}

extension LocationConfig {
    /// The choices of a field, from its options or from where its options_from points.
    public func options(_ field: FormField) -> [String] {
        guard let path = field.optionsFrom else { return field.options }
        let value = path.split(separator: ".").reduce(Optional(json)) { $0?[String($1)] }
        return value?.array?.compactMap(\.string) ?? []
    }
}

extension FieldType {
    /// How dates and times are kept: 2026-12-24, 09:15 and 2026-12-24 09:15, as on the clock where they were
    /// filled in. nil for the other types.
    private var dateFormat: String? {
        switch self {
        case .date: "yyyy-MM-dd"
        case .time: "HH:mm"
        case .datetime: "yyyy-MM-dd HH:mm"
        default: nil
        }
    }

    private var formatter: DateFormatter? {
        guard let dateFormat else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt
        formatter.dateFormat = dateFormat
        return formatter
    }

    /// In GMT, so show and pick it in GMT too: that way no time zone or clock change can shift it.
    /// nil when the text isn't in this type's format, like a date typed another way in QBench.
    public func date(from text: String) -> Date? {
        guard let formatter, let date = formatter.date(from: text), formatter.string(from: date) == text else { return nil }
        return date
    }

    /// The text to keep for a date from `date(from:)` or a picker in GMT. nil for the other types.
    public func text(from date: Date) -> String? { formatter?.string(from: date) }

    /// What the clock on the wall says, as text to keep.
    public func now(_ date: Date = Date(), in timeZone: TimeZone = .current) -> String? {
        text(from: date.addingTimeInterval(TimeInterval(timeZone.secondsFromGMT(for: date))))
    }
}

/// The text of the simpler controls.
public enum FormValue {
    /// Whether Send takes it for a number. Empty is fine.
    public static func isNumber(_ text: String?) -> Bool { WritebackValue.isNumber(text) }

    /// A checkbox: the same words Send takes for ticked.
    public static func isTicked(_ text: String?) -> Bool { WritebackValue.toAPI(text, .bool) == .bool(true) }

    public static func ticked(_ isTicked: Bool) -> String? { isTicked ? "Yes" : nil }

    /// The choices in a multi field, "Ethanol, Butane".
    public static func items(_ text: String?) -> [String] {
        WritebackValue.toAPI(text, .list).array?.compactMap(\.string) ?? []
    }

    /// Adds or removes one choice and leaves the rest, also ones that aren't among the options.
    public static func toggle(_ item: String, in text: String?) -> String? {
        var items = items(text)
        if items.contains(item) { items.removeAll { $0 == item } } else { items.append(item) }
        return items.isEmpty ? nil : items.joined(separator: ", ")
    }
}
