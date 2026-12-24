/// An order as someone types it: its number ("17302") or its display id ("VGCC17302", letters plus the number).
public struct OrderReference: Equatable, Sendable {
    /// The number QBench finds the order by.
    public let id: String
    /// What was typed, when it had letters. The order's own display id must then be the same.
    public let displayId: String?

    /// nil when it can't be an order.
    public init?(typed: String) {
        let text = typed.filter { !$0.isWhitespace }.uppercased()
        let letters = text.prefix { ("A"..."Z").contains($0) }
        let digits = text.dropFirst(letters.count)
        guard !digits.isEmpty, digits.utf8.allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
        let number = digits.drop { $0 == "0" }
        guard (1...18).contains(number.count) else { return nil }
        id = String(number)
        displayId = letters.isEmpty ? nil : text
    }

    /// Catches a wrong prefix or a mistyped digit: throws unless `order` is what was typed.
    public func check(_ order: Order) throws {
        guard order.id == id else {
            throw DownloadError.mismatch("This is order \(order.id), not \(id).")
        }
        if let displayId, displayId != (order.displayId ?? order.id).uppercased() {
            throw DownloadError.mismatch("You typed \(displayId), but order \(id) is \(order.displayId ?? order.id). "
                + "Check the order number.")
        }
    }
}
