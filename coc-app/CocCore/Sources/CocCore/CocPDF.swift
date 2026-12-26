import CoreGraphics
import CoreText
import Foundation
import ImageIO

// The COC as a PDF: letter size, landscape, like the paper form. The first page is laid out by the config (form.print),
// the samples follow in a table, and then everything that was changed on the iPad. It becomes the record once the COC is gone from the iPad, so everything that was filled
// in or signed is on it, also what the layout doesn't mention.

extension CocPackage {
    /// nil without a config, which says what is on the form.
    public var pdf: Data? {
        guard let config else { return nil }
        // the first time only to count the pages
        let pages = CocPDF(self, config, pageCount: 0).draw().pages
        return CocPDF(self, config, pageCount: pages).draw().data
    }

    /// "COC 12345 2026-12-25 191204.pdf": the order, and when it was finalized, by the clock where it was signed last.
    public var pdfName: String {
        "COC \(orderInFileName) \(state.finalizedAt.flatMap { signingClock($0, "yyyy-MM-dd HHmmss") } ?? "draft").pdf"
    }

    /// "coc-12345-20261225-191204.package.json": the same for the package itself. No spaces, because it is typed on a laptop.
    public var exportName: String {
        let time = state.finalizedAt.flatMap { signingClock($0, "yyyyMMdd-HHmmss") } ?? "draft"
        return "coc-\(orderInFileName.replacing(" ", with: "-"))-\(time).package.json"
    }

    private var orderInFileName: String {
        String((document.order.displayId ?? document.order.id).map { ($0.isASCII && ($0.isLetter || $0.isNumber)) || "-_ ".contains($0) ? $0 : "-" })  // what the relay takes
    }

    /// A timestamp by the clock of the last signature.
    func signingClock(_ timestamp: String, _ format: String) -> String? {
        let last = state.signatures.values.max { $0.signedAt < $1.signedAt }
        return clock(timestamp, format, offset: last?.tzOffsetMin)
    }
}

/// `offset`: Signature.tzOffsetMin. The same on every device, whatever its region or time zone.
private func clock(_ timestamp: String, _ format: String = "MM/dd/yyyy h:mm a", offset: Int?) -> String? {
    guard let date = date(timestamp: timestamp) else { return nil }
    return formatted(date, format, TimeZone(secondsFromGMT: -(offset ?? 0) * 60) ?? .gmt)
}

private func formatted(_ date: Date, _ format: String, _ zone: TimeZone) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = zone
    formatter.dateFormat = format
    return formatter.string(from: date)
}

extension FieldType {
    /// A value on paper.
    func printed(_ value: String?) -> String {
        if self == .checkbox { return FormValue.isTicked(value) ? "Yes" : "No" }
        guard let value = value?.trimmed, let date = date(from: value) else { return value?.trimmed ?? "" }
        return formatted(date, self == .date ? "MM/dd/yyyy" : self == .time ? "h:mm a" : "MM/dd/yyyy h:mm a", .gmt)
    }
}

private struct Font {
    let ct: CTFont
    let size: CGFloat
    var lineHeight: CGFloat { (size * 1.22).rounded(.up) }

    init(_ size: CGFloat, bold: Bool = false) {
        ct = CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, size, nil)
        self.size = size
    }

    func line(_ text: String) -> CTLine { CTLineCreateWithAttributedString(attributed(text)) }

    func width(_ text: String) -> CGFloat { CTLineGetTypographicBounds(line(text), nil, nil, nil) }

    /// Broken between words, and within one that is wider than a line.
    func lines(_ text: String, _ width: CGFloat) -> [CTLine] {
        text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).flatMap { part in
            let part = attributed(String(part)), setter = CTTypesetterCreateWithAttributedString(part)
            var lines: [CTLine] = [], start = 0
            repeat {
                let count = part.length == 0 ? 0 : max(1, CTTypesetterSuggestLineBreak(setter, start, Double(max(width, 1))))
                lines.append(CTTypesetterCreateLine(setter, CFRange(location: start, length: count)))
                start += count
            } while start < part.length
            return lines
        }
    }

    private func attributed(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): ct,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ])
    }
}

/// Draws one PDF. Lengths are in points, y goes down from the top of the page.
private final class CocPDF {
    static let page = CGSize(width: 792, height: 612)
    static let left: CGFloat = 36, right = page.width - 36, top: CGFloat = 86, bottom = page.height - 44
    static let width = right - left

    let package: CocPackage
    let config: LocationConfig
    let pageCount: Int
    let data = NSMutableData()
    let context: CGContext?
    var pages = 0
    var y: CGFloat = 0
    let body = Font(9), statement = Font(8.5), bold = Font(9, bold: true), small = Font(7), table = Font(7.5), tableBold = Font(7.5, bold: true)

    init(_ package: CocPackage, _ config: LocationConfig, pageCount: Int) {
        self.package = package
        self.config = config
        self.pageCount = pageCount
        var box = CGRect(origin: .zero, size: Self.page)
        let title = "\(package.document.lab.formTitle) \(package.document.order.displayId ?? package.document.order.id)"
        context = CGDataConsumer(data: data).flatMap {
            CGContext(consumer: $0, mediaBox: &box, [kCGPDFContextTitle: title] as CFDictionary)
        }
    }

    func draw() -> (data: Data, pages: Int) {
        newPage()
        for section in sections() { draw(section) }
        drawSamples()
        drawHistory()
        context?.endPDFPage()
        context?.closePDF()
        return (data as Data, pages)
    }

    // MARK: drawing

    func draw(_ line: CTLine, _ x: CGFloat, baseline: CGFloat) {
        context?.textPosition = CGPoint(x: x, y: Self.page.height - baseline)
        if let context { CTLineDraw(line, context) }
    }

    func draw(_ text: String, _ font: Font, _ x: CGFloat, baseline: CGFloat, alignment: CGFloat = 0) {
        draw(font.line(text), x - font.width(text) * alignment, baseline: baseline)
    }

    func rule(_ from: CGPoint, _ to: CGPoint, _ width: CGFloat = 0.5) {
        context?.setLineWidth(width)
        context?.move(to: CGPoint(x: from.x, y: Self.page.height - from.y))
        context?.addLine(to: CGPoint(x: to.x, y: Self.page.height - to.y))
        context?.strokePath()
    }

    func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, filled: Bool = false) {
        let rect = CGRect(x: x, y: Self.page.height - y - height, width: width, height: height)
        if filled {
            context?.setFillColor(gray: 0.86, alpha: 1)
            context?.fill(rect)
            context?.setFillColor(gray: 0, alpha: 1)
        }
        context?.setLineWidth(0.5)
        context?.stroke(rect)
    }

    /// As large as fits, at the bottom left of the area. Returns its width.
    @discardableResult
    func draw(_ image: CGImage, _ x: CGFloat, bottom: CGFloat, _ size: CGSize) -> CGFloat {
        let scale = min(size.width / CGFloat(image.width), size.height / CGFloat(image.height))
        let fitted = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        context?.draw(image, in: CGRect(origin: CGPoint(x: x, y: Self.page.height - bottom), size: fitted))
        return fitted.width
    }

    // MARK: every page

    func newPage() {
        if pages > 0 { context?.endPDFPage() }
        pages += 1
        context?.beginPDFPage(nil)
        context?.setFillColor(gray: 0, alpha: 1)
        context?.setStrokeColor(gray: 0, alpha: 1)

        let lab = package.document.lab, order = package.document.order
        if let logo = image(lab.logoDataURI) { draw(logo, Self.left, bottom: 74, CGSize(width: 110, height: 50)) }
        let form = "\(lab.formTitle)      \(lab.formNumber) v.\(lab.formVersion)      effective: \(lab.effectiveDate)"
        draw(form, Font(10), Self.page.width / 2, baseline: 44, alignment: 0.5)
        draw(lab.addressLine ?? lab.name, Font(10), Self.page.width / 2, baseline: 58, alignment: 0.5)
        draw("Order \(order.displayId ?? order.id)", bold, Self.right, baseline: 44, alignment: 1)
        // on every page, as sheets can get separated
        if let customer = body.lines(order.customer.name, 150).first { draw(customer, Self.right - CTLineGetTypographicBounds(customer, nil, nil, nil), baseline: 58) }

        let y = Self.page.height - 26
        draw(config.form.print?.footer ?? lab.copyright ?? "", small, Self.left, baseline: y)
        draw(finalized, Font(6), Self.page.width / 2, baseline: y, alignment: 0.5)
        draw("Page \(pages) of \(pageCount)", small, Self.right, baseline: y, alignment: 1)
        self.y = Self.top
    }

    /// The hash is a second copy, to compare the file with.
    var finalized: String {
        guard package.state.status == .finalized, let at = package.state.finalizedAt else { return "Not finalized" }
        return "Finalized \(package.signingClock(at, "MM/dd/yyyy h:mm a") ?? at)   Document hash \(package.state.documentHash ?? "none")"
    }

    // MARK: fields and signatures

    struct Cell {
        /// Before the value, or above it.
        var label = ""
        var value = ""
        var signature: Signature?
        var width = 1.0
        /// Text over the whole width, without a line to write on.
        var isText = false
        var isAbove = false
    }

    struct CellSection {
        let label: String?
        var rows: [[Cell]]
    }

    func cell(_ content: PrintItem.Content, label: String? = nil, width: Double = 1) -> Cell {
        let customer = package.document.order.customer
        switch content {
        case .field(let id):
            guard let field = config.form.sections.flatMap(\.fields).first(where: { $0.id == id }) else { return Cell(isText: true) }
            return Cell(label: label ?? field.label, value: value(field), width: width, isAbove: field.multiline)
        case .signature(let role):
            let own = config.signatures.first { $0.role == role }.map { "\($0.label) Signature" }
            return Cell(label: label ?? own ?? role.rawValue, signature: package.state.signatures[role.rawValue], width: width)
        case .show(.terms): return Cell(value: package.document.lab.termsText ?? "", isText: true)
        case .statement(let role):
            return Cell(value: config.signatures.first { $0.role == role }?.statement ?? "", isText: true)
        case .text(let text): return Cell(value: text, isText: true)
        case .show(.customerName): return Cell(label: label ?? "Customer", value: customer.name, width: width)
        case .show(.customerLicense): return Cell(label: label ?? "License Number", value: customer.licenseNumber ?? "", width: width)
        case .show(.customerAddress): return Cell(label: label ?? "Address", value: customer.addressLines.joined(separator: ", "), width: width)
        case .show(.customerPhone): return Cell(label: label ?? "Phone", value: customer.phone ?? "", width: width)
        }
    }

    func value(_ field: FormField) -> String {
        guard field.type == .contact else { return field.type.printed(package.value(field)) }
        guard let contact = package.chosenContact ?? package.downloadedContact else { return "" }
        let name = [contact.firstName, contact.lastName].compactMap(\.self).joined(separator: " ")
        return [name, contact.email, contact.phone].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// By the config, then what it leaves out.
    func sections() -> [CellSection] {
        guard let layout = config.form.print else { return formSections() }
        var out = layout.sections.map { section in
            CellSection(label: section.label, rows: section.rows.map { $0.map { cell($0.content, label: $0.label, width: $0.width) } })
        }
        let printed = layout.sections.flatMap(\.rows).flatMap { $0 }.map(\.content)
        let fields = config.form.sections.flatMap(\.fields).filter { !printed.contains(.field($0.id)) && !value($0).isEmpty }
        let signed = SignatureRole.allCases.filter { package.state.signatures.contains($0.rawValue) && !printed.contains(.signature($0)) }
        let rest = fields.map { cell(.field($0.id)) } + signed.map { cell(.signature($0)) }
        if !rest.isEmpty { out.append(CellSection(label: "Other Details", rows: rows(rest))) }
        return out
    }

    /// Without a layout: as the app shows it.
    func formSections() -> [CellSection] {
        let customer = [cell(.show(.customerName), label: "Name"), cell(.show(.customerLicense)), cell(.show(.customerAddress)), cell(.show(.customerPhone))]
        var out = [CellSection(label: "Customer", rows: rows(customer))]
        func signed(_ section: FormSection?) -> [[Cell]] {
            config.signatures(in: section).flatMap { signature -> [[Cell]] in
                let terms = signature.role == .client ? [[cell(.show(.terms))]] : []
                let statement = signature.statement == nil ? [] : [[cell(.statement(signature.role))]]
                return terms + statement + [[cell(.signature(signature.role))]]
            }
        }
        for section in config.form.sections {
            out.append(CellSection(label: section.label, rows: rows(section.fields.map { cell(.field($0.id)) }) + signed(section)))
        }
        let others = signed(nil)
        if !others.isEmpty { out.append(CellSection(label: "Signatures", rows: others)) }
        let missing = SignatureRole.allCases.filter { role in
            package.state.signatures.contains(role.rawValue) && !config.signatures.contains { $0.role == role }
        }
        if !missing.isEmpty { out.append(CellSection(label: "Other Signatures", rows: missing.map { [cell(.signature($0))] })) }
        return out
    }

    /// As many beside each other as fit with room for their values.
    func rows(_ cells: [Cell]) -> [[Cell]] {
        var rows: [[Cell]] = [], used: CGFloat = 0
        for var cell in cells {
            let needed = body.width(cell.label + ": ") + max(90, min(body.width(cell.value) + 4, 260)) + Self.gap
            let isWhole = cell.isAbove || needed > Self.width
            if !isWhole, var row = rows.last, used + needed <= Self.width, row.last?.isAbove == false {
                cell.width = needed
                row.append(cell)
                rows[rows.count - 1] = row
                used += needed
            } else {
                cell.width = needed
                rows.append([cell])
                used = needed
            }
        }
        return rows
    }

    static let gap: CGFloat = 12

    func draw(_ section: CellSection) {
        let label: CGFloat = section.label == nil ? 0 : 16
        if y + label + 30 > Self.bottom { newPage() }
        if let text = section.label {
            draw(text + ":", bold, Self.left, baseline: y + 10)
            y += label
        }
        for row in section.rows { draw(row) }
        y += 6
    }

    /// Text laid out in its place: what goes on each line.
    struct Placed {
        var lines: [[(x: CGFloat, line: CTLine)]] = []
        /// From where to where a line to write on goes, under the last one.
        var rule: (CGFloat, CGFloat)?
        var signature: Signature?
    }

    func place(_ cell: Cell, _ x: CGFloat, _ width: CGFloat) -> Placed {
        if cell.isText { return Placed(lines: cell.value.isEmpty ? [] : statement.lines(cell.value, width).map { [(x, $0)] }) }
        let title = cell.label.isEmpty || cell.label.hasSuffix("?") ? cell.label : cell.label + ":"
        let label = title.isEmpty ? "" : title + " ", labelWidth = body.width(label)
        if cell.isAbove || labelWidth > width * 0.7 {
            let above = title.isEmpty ? [] : body.lines(title, width).map { [(x, $0)] }
            return Placed(lines: above + body.lines(cell.value, width).map { [(x, $0)] }, rule: (x, x + width), signature: cell.signature)
        }
        let start = x + labelWidth
        var lines = body.lines(cell.value, width - labelWidth - 2).map { [(start + 2, $0)] }
        lines[0].insert((x, body.line(label)), at: 0)
        return Placed(lines: lines, rule: (start, x + width), signature: cell.signature)
    }

    /// The values stand on the same line, as on paper. A row goes to the next page whole, unless it is longer than one.
    func draw(_ cells: [Cell]) {
        let shares = cells.reduce(0) { $0 + $1.width }, room = Self.width - Self.gap * CGFloat(cells.count - 1)
        var x = Self.left, placed: [Placed] = []
        for cell in cells {
            let width = room * CGFloat(cell.width / shares)
            placed.append(place(cell, x, width))
            x += width + Self.gap
        }
        let count = placed.map(\.lines.count).max() ?? 0
        guard count > 0 else { return }
        let lineHeight = body.lineHeight + 1, hasSignature = placed.contains { $0.signature != nil }
        let above: CGFloat = hasSignature ? 20 : 3, after: CGFloat = 5
        let height = above + CGFloat(count) * lineHeight + after
        if y + height > Self.bottom, y > Self.top { newPage() }
        y += above
        for index in 0..<count {
            if y + lineHeight > Self.bottom { newPage() }
            for cell in placed {
                let own = index - (count - cell.lines.count)
                guard own >= 0 else { continue }
                for part in cell.lines[own] { draw(part.line, part.x, baseline: y + body.size) }
            }
            y += lineHeight
        }
        for cell in placed {
            guard let (from, to) = cell.rule else { continue }
            rule(CGPoint(x: from, y: y), CGPoint(x: to, y: y))
            guard let signature = cell.signature else { continue }
            let time = clock(signature.signedAt, offset: signature.tzOffsetMin) ?? signature.signedAt
            var end = from + 4
            if let image = image(signature.imagePNG) {
                end += draw(image, end, bottom: y - 1, CGSize(width: max(to - from - small.width(time) - 12, 20), height: 28)) + 6
            } else {
                draw("Signed", body, end, baseline: y - 3)
                end += body.width("Signed") + 6
            }
            draw(time, small, max(end, to - small.width(time)), baseline: y - 3)
        }
        y += after
    }

    func image(_ dataURI: String?) -> CGImage? {
        guard let dataURI, let comma = dataURI.firstIndex(of: ","),
              let data = Data(base64Encoded: String(dataURI[dataURI.index(after: comma)...])),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    // MARK: history

    func drawHistory() {
        let titles = ["Time", "What", "Before", "After"], widths: [CGFloat] = [92, 268, 180, 180]
        let rows = package.state.audit.map { [package.signingClock($0.at, "MM/dd/yyyy h:mm a") ?? $0.at] + change($0) }
        guard !rows.isEmpty else { return }

        func header() {
            newPage()
            box(Self.left, y, Self.width, 14, filled: true)
            draw("Change History", tableBold, Self.left + 4, baseline: y + 10)
            y += 14
            row(titles.map { [tableBold.line($0)] }, 14)
        }
        /// One row of cells, in boxes.
        func row(_ cells: [[CTLine]], _ height: CGFloat) {
            var x = Self.left
            for (lines, width) in zip(cells, widths) {
                box(x, y, width, height)
                for (index, line) in lines.enumerated() { draw(line, x + 3, baseline: y + 10 + CGFloat(index) * table.lineHeight) }
                x += width
            }
            y += height
        }

        header()
        for texts in rows {
            var cells = zip(texts, widths).map { $0.isEmpty ? [] : table.lines($0, $1 - 6) }
            repeat {
                let count = max(1, cells.map(\.count).max() ?? 1)
                // whole on the next page, unless it is longer than one
                if y + CGFloat(min(count, 40)) * table.lineHeight + 5 > Self.bottom { header() }
                let fitting = min(count, Int((Self.bottom - y - 5) / table.lineHeight))
                row(cells.map { Array($0.prefix(fitting)) }, CGFloat(fitting) * table.lineHeight + 5)
                cells = cells.map { Array($0.dropFirst(fitting)) }
            } while cells.contains { !$0.isEmpty }
        }
    }

    /// What was changed, from what, to what.
    func change(_ entry: AuditEntry) -> [String] {
        let role = entry.target.flatMap(SignatureRole.init)
        let signature = (config.signatures.first { $0.role == role }?.label ?? entry.target ?? "") + " Signature"
        switch entry.action {
        case .opened: return ["Opened for the first time", "", ""]
        case .finalized: return ["Finalized", "", ""]
        case .signed: return [signature, "", "Signed by \(entry.to?.text ?? "")"]
        case .signatureVoided: return [signature, "Signed by \(entry.from?.text ?? "")", "Removed"]
        case .contactChosen:
            func name(_ id: JSONValue?) -> String {
                guard let id = id?.text else { return "" }
                let contact = package.document.order.customer.contacts.first { $0.id == id }
                let name = [contact?.firstName, contact?.lastName].compactMap(\.self).joined(separator: " ")
                return name.isEmpty ? contact?.email ?? id : name
            }
            let label = config.form.sections.flatMap(\.fields).first { $0.type == .contact }?.label ?? "Contact"
            return [label, name(entry.from), name(entry.to)]
        case .sampleAdded: return [sample(entry.target), "", "Added"]
        case .sampleRemoved: return [sample(entry.target), entry.from?.text ?? "", "Removed"]
        case .columnTicked, .columnUnticked:
            let column = config.assayColumns.first { $0.key == entry.note }?.label ?? entry.note ?? ""
            let isTicked = entry.action == .columnTicked
            return ["\(sample(entry.target)): \(column)", isTicked ? "" : "Ticked", isTicked ? "Ticked" : "Not ticked"]
        case .fieldChanged:
            let field: FormField?, label: String
            if let note = entry.note {
                field = config.form.sampleFields.first { $0.id == note }
                label = "\(sample(entry.target)): \(field?.label ?? note)"
            } else {
                field = config.form.sections.flatMap(\.fields).first { $0.id == entry.target }
                label = field?.label ?? entry.target ?? ""
            }
            return [label] + [entry.from, entry.to].map { value in value?.text.map { field?.type.printed($0) ?? $0 } ?? "" }
        }
    }

    /// With its number in the table of samples.
    func sample(_ target: String?) -> String {
        let id = package.sampleIDs.first { id in
            switch id { case .downloaded(let id), .new(let id): id == target }
        }
        guard let id, let index = package.sampleIDs.firstIndex(of: id) else { return "A sample that was removed" }
        return "Sample \(index + 1)" + (package.name(of: id).map { " (\($0))" } ?? "")
    }

    // MARK: samples

    enum Mark {
        case tick
        case text(String)
    }

    /// A tick, or what the config prints for one. Some tests of a column that isn't ticked: which ones.
    func mark(_ column: AssayColumn, _ id: SampleID) -> Mark {
        switch package.tick(column, of: id) {
        case .empty: .text("")
        case .ticked, .inQBench, .partly(ticked: true): column.displayText.map(Mark.text) ?? .tick
        case .partly(ticked: false): .text(package.tests(column, of: id).joined(separator: " "))
        }
    }

    func drawSamples() {
        let ids = package.sampleIDs, fields = config.form.sampleFields, columns = config.assayColumns
        let texts = ids.map { id in fields.map { $0.type.printed(package.value($0.id, of: id)) } }
        let number: CGFloat = 22, tick: CGFloat = min(24, (Self.width * 0.45) / CGFloat(max(columns.count, 1)))
        let ticksWidth = tick * CGFloat(columns.count)
        let widths = widths(fields.map(\.label), texts, Self.width - number - ticksWidth)
        let headers = columns.map { tableBold.lines($0.label, 96) }
        let titles = zip(fields, widths).map { tableBold.lines($0.label, $1 - 6) }
        let titleHeight = max((headers.flatMap { $0 }.map { CTLineGetTypographicBounds($0, nil, nil, nil) }.max() ?? 0) + 10,
                              CGFloat(titles.map(\.count).max() ?? 1) * table.lineHeight + 8)

        func header() {
            newPage()
            let band: CGFloat = 14, start = Self.right - ticksWidth
            box(Self.left, y, Self.width - ticksWidth, band, filled: true)
            draw("Sample Information", tableBold, Self.left + 4, baseline: y + 10)
            if !columns.isEmpty {
                box(start, y, ticksWidth, band, filled: true)
                draw("Sample Analysis", tableBold, start + 4, baseline: y + 10)
            }
            y += band
            box(Self.left, y, number, titleHeight)
            draw("#", tableBold, Self.left + number / 2, baseline: y + titleHeight - 5, alignment: 0.5)
            var x = Self.left + number
            for (lines, width) in zip(titles, widths) {
                box(x, y, width, titleHeight)
                for (index, line) in lines.enumerated() {
                    draw(line, x + 3, baseline: y + titleHeight - 5 - CGFloat(lines.count - 1 - index) * table.lineHeight)
                }
                x += width
            }
            for lines in headers {
                box(x, y, tick, titleHeight)
                context?.saveGState()
                context?.translateBy(x: x + tick / 2 - CGFloat(lines.count) * table.lineHeight / 2, y: Self.page.height - y - titleHeight + 5)
                context?.rotate(by: .pi / 2)
                for (index, line) in lines.enumerated() {
                    context?.textPosition = CGPoint(x: 0, y: -CGFloat(index) * table.lineHeight - table.size)
                    if let context { CTLineDraw(line, context) }
                }
                context?.restoreGState()
                x += tick
            }
            y += titleHeight
        }

        header()
        for (index, id) in ids.enumerated() {
            let cells = zip(texts[index], widths).map { $0.isEmpty ? [] : table.lines($0, $1 - 6) }
            let marks = columns.map { mark($0, id) }
            let count = max(1, cells.map(\.count).max() ?? 1)
            // a value longer than a page goes on the next one
            var first = 0
            while first < count {
                let rest = CGFloat(count - first) * table.lineHeight + 8
                if y + min(rest, Self.bottom - Self.top - titleHeight - 14) > Self.bottom { header() }
                let fitting = max(1, min(count - first, Int((Self.bottom - y - 8) / table.lineHeight)))
                let height = max(18, CGFloat(fitting) * table.lineHeight + 8)
                box(Self.left, y, number, height)
                if first == 0 { draw("\(index + 1)", table, Self.left + number / 2, baseline: y + 12, alignment: 0.5) }
                var x = Self.left + number
                for (lines, width) in zip(cells, widths) {
                    box(x, y, width, height)
                    for (row, line) in lines.dropFirst(first).prefix(fitting).enumerated() {
                        draw(line, x + 3, baseline: y + 12 + CGFloat(row) * table.lineHeight)
                    }
                    x += width
                }
                for mark in marks {
                    box(x, y, tick, height)
                    if first == 0 { draw(mark, x, tick) }
                    x += tick
                }
                y += height
                first += fitting
            }
        }
        if ids.isEmpty { draw("No samples", table, Self.left + 4, baseline: y + 12) }
    }

    func draw(_ mark: Mark, _ x: CGFloat, _ width: CGFloat) {
        switch mark {
        case .tick:
            // drawn, so it doesn't depend on a font
            let middle = x + width / 2
            rule(CGPoint(x: middle - 4, y: y + 9), CGPoint(x: middle - 1.2, y: y + 12.5), 1.4)
            rule(CGPoint(x: middle - 1.6, y: y + 12.5), CGPoint(x: middle + 4.5, y: y + 5), 1.4)
        case .text(let text):
            let font = Font(6)
            for (index, line) in font.lines(text, width - 2).prefix(3).enumerated() where !text.isEmpty {
                draw(line, x + (width - CTLineGetTypographicBounds(line, nil, nil, nil)) / 2, baseline: y + 11 + CGFloat(index) * 6)
            }
        }
    }

    /// The columns' widths: at least the longest word where that fits, the rest by how much is in them.
    func widths(_ labels: [String], _ texts: [[String]], _ total: CGFloat) -> [CGFloat] {
        guard !labels.isEmpty else { return [] }
        let sizes = labels.enumerated().map { index, label -> (least: CGFloat, wanted: CGFloat) in
            let values = texts.map { $0[index] }
            let words = label.split(separator: " ").map { tableBold.width(String($0)) }
                + values.flatMap { $0.split(whereSeparator: \.isWhitespace).map { table.width(String($0)) } }
            let whole = values.map { table.width($0) } + [tableBold.width(label) / 2]
            let least = min(words.max() ?? 0, 110) + 8
            return (least, max(least, min(whole.max() ?? 0, 170) + 8))
        }
        let least = sizes.reduce(0) { $0 + $1.least }
        guard least < total else {
            // too many columns: the widest give way first, so that only the longest words are broken
            var cap = sizes.map(\.least).max() ?? 0
            while cap > 1, sizes.reduce(0, { $0 + min($1.least, cap) }) > total { cap -= 0.5 }
            let used = sizes.reduce(0) { $0 + min($1.least, cap) }
            return sizes.map { min($0.least, cap) * total / used }
        }
        let more = sizes.reduce(0) { $0 + $1.wanted - $1.least }
        // whatever is left over after that is shared
        let given = more == 0 ? 0 : min(1, (total - least) / more), left = (total - least - more * given) / CGFloat(sizes.count)
        return sizes.map { $0.least + ($0.wanted - $0.least) * given + left }
    }
}
