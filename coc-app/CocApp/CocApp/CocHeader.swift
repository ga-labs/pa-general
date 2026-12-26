import CocCore
import SwiftUI

/// From a download to QBench, in the order it is done.
enum CocStep: Int, CaseIterable {
    case fillIn, sign, finalize, send

    enum Mark: Equatable {
        case done, current, upcoming
        /// Something has to be done about it.
        case attention
    }
}

extension CocPackage {
    /// Steps that are done. Blank fields don't keep anybody from signing, so once all have signed it is filled in.
    var stepsDone: Int {
        if sendStatus.isDone { return 4 }
        guard isEditable else { return 3 }
        guard sampleIDs.allSatisfy({ problems(of: $0).isEmpty }) else { return 0 }
        let isFilledIn = blankFields().isEmpty
        if missingSignatures.isEmpty && (isFilledIn || !document.lab.requiredSignatures.isEmpty) { return 2 }
        return isFilledIn ? 1 : 0
    }

    func mark(_ step: CocStep) -> CocStep.Mark {
        let done = stepsDone
        if step.rawValue < done { return .done }
        if step.rawValue > done { return .upcoming }
        return sendStatus == .partlySent ? .attention : .current
    }

    /// "1 of 3", while signatures are being collected.
    var signedCount: String? {
        let required = document.lab.requiredSignatures.count
        return isEditable && required > 0 ? "\(required - missingSignatures.count) of \(required)" : nil
    }
}

/// The top of a COC: which one it is, and how far it is.
struct CocHeader: View {
    let package: CocPackage
    /// The file was changed after it was finalized: not to be sent.
    let isChanged: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text(package.title).font(.title.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if !(isChanged && package.sendStatus == .readyToSend) { SendStatusLabel(status: package.sendStatus) }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(package.customerName).font(.title3)
                Text(details).font(.subheadline).foregroundStyle(.white.opacity(0.8))
            }
            Rectangle().fill(Color.brandLime.opacity(0.4)).frame(height: 1)
            HStack(alignment: .top, spacing: 0) {
                ForEach(CocStep.allCases, id: \.self) { step in
                    if step != .fillIn {
                        Image(systemName: "arrow.right").font(.footnote.bold()).foregroundStyle(Color.brandLime.opacity(0.6))
                            .frame(height: StepView.size).accessibilityHidden(true)
                    }
                    StepView(step: step, mark: isChanged && step == .send ? .attention : package.mark(step),
                             detail: step == .sign ? package.signedCount : nil)
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
        .foregroundStyle(.white)
        .padding(20)
        .background(Color.brandOlive)
        .environment(\.colorScheme, .dark)  // for what is on it
    }

    private var details: String {
        [package.location?.uppercased(), "Received: \(package.document.order["date_received"] ?? "not set")"]
            .compactMap(\.self).joined(separator: " · ")
    }
}

private struct StepView: View {
    static let size = 48.0
    let step: CocStep
    let mark: CocStep.Mark
    let detail: String?

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: mark == .done ? "checkmark" : mark == .attention ? "exclamationmark" : symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(mark == .done || mark == .attention ? Color.brandOlive : .white)
                .frame(width: Self.size, height: Self.size)
                .background {
                    switch mark {
                    case .done: Hexagon().fill(Color.brandLime)
                    case .attention: Hexagon().fill(.orange)
                    case .current: Hexagon().strokeBorder(Color.brandLime, lineWidth: 3)
                    case .upcoming: Hexagon().strokeBorder(Color.brandLime.opacity(0.5), lineWidth: 1.5)
                    }
                }
            Text(label).font(.footnote.weight(mark == .current ? .bold : .regular))
            if let detail { Text(detail).font(.caption) }
        }
        .opacity(mark == .upcoming ? 0.7 : 1)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([label, detail].compactMap(\.self).joined(separator: ", "))
        .accessibilityValue(spoken)
    }

    private var label: String {
        switch step {
        case .fillIn: "Fill In"
        case .sign: "Sign"
        case .finalize: "Finalize"
        case .send: "Send"
        }
    }

    private var symbol: String {
        switch step {
        case .fillIn: "pencil"
        case .sign: "signature"
        case .finalize: "checkmark.seal"
        case .send: "paperplane"
        }
    }

    private var spoken: String {
        switch mark {
        case .done: "Done"
        case .current: "Next"
        case .upcoming: "Later"
        case .attention: "Needs attention"
        }
    }
}
