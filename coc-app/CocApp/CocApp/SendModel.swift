import CocCore
import Foundation
import Observation

/// Sending one finalized COC: first what would be sent, then sending it.
@MainActor @Observable
final class SendModel: Identifiable {
    enum Step: Equatable {
        case checking
        /// What would be sent, or why it can't be.
        case review(Attempt)
        case sending
        case finished(Attempt)
    }

    /// One dry run or send. `log` is called for every call that was done, `save` when something must not be forgotten.
    typealias Send = @Sendable (_ package: CocPackage, _ dryRun: Bool, _ log: @escaping @Sendable (String) -> Void) async -> Pusher.Outcome

    private(set) var step = Step.checking
    private(set) var package: CocPackage
    /// How far the sending is, from 0 to 1.
    private(set) var progress = 0.0

    private let send: Send
    /// With the package as it is after the send.
    private let sent: (CocPackage) -> Void
    private var calls = 0

    init(_ package: CocPackage, send: @escaping Send, sent: @escaping (CocPackage) -> Void) {
        self.package = package
        self.send = send
        self.sent = sent
    }

    var isSending: Bool { step == .sending }

    /// Changes nothing.
    func check() async {
        guard !isSending else { return }
        step = .checking
        let outcome = await send(package, true) { _ in }
        guard step == .checking else { return }
        step = .review(outcome.attempt)
    }

    func start() async {
        guard case .review(let review) = step, review.result != .refused, review.result != .interrupted else { return }
        let total = Double(max(review.planned.count, 1))
        calls = 0
        progress = 0
        step = .sending
        let outcome = await send(package, false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.calls += 1
                self.progress = min(Double(self.calls) / total, 1)
            }
        }
        package = outcome.package
        // saves it once more, and says so when that doesn't work
        sent(outcome.package)
        step = .finished(outcome.attempt)
    }

    /// Through the relay, with the PDF.
    nonisolated static func live(_ enrollment: Enrollment) -> Send {
        { package, dryRun, log in
            func refused(_ why: String) -> Pusher.Outcome { Pusher.Outcome(package: package, refused: why) }
            guard !package.wasChangedAfterFinalizing else { return refused("This COC was changed after it was finalized") }
            guard let location = package.location, enrollment.locations.contains(location) else {
                return refused("This iPad is not enrolled for \(package.location?.uppercased() ?? "this COC's location"). Ask the admin")
            }
            let client = RelayClient(enrollment, location: location)
            guard let pdf = PDFToAttach(package, client: client) else { return refused("The PDF can't be made") }
            do {
                let store = try PackageStore.standard()
                return await Pusher.push(package, client: client, pdf: pdf, dryRun: dryRun, log: log, save: store.save)
            } catch {
                return refused("The saved COCs can't be opened: \(error.localizedDescription)")
            }
        }
    }
}

extension Attempt {
    /// Why it stopped, for the person holding the iPad.
    var stopReason: String { stoppedBy?.explanation ?? error ?? "It was cut off." }
}

extension CocPackage {
    /// A conflict or error with the names on the form: "order email_to: …" and "sample 203 lab_weight_g: …" have QBench's.
    func readable(_ line: String) -> String {
        guard let config, let match = line.wholeMatch(of: /(?s)(?:order|sample (\S+)) (\w+): (.*)/) else { return line }
        let (_, sampleId, name, rest) = match.output
        guard let sampleId else {
            let field = config.writeback.order.first { $0.value.field == name }?.key
            let label = config.form.sections.flatMap(\.fields).first { $0.id == field }?.label
                ?? (config.writeback.contact.contains { $0.value.field == name } ? "Contact" : String(name))
            return "\(label): \(rest)"
        }
        let id = SampleID.downloaded(String(sampleId))
        let field = config.writeback.sample.first { $0.value.field == name }?.key
        let label = config.form.sampleFields.first { $0.id == field }?.label ?? String(name)
        return "\(sampleIDs.contains(id) ? longTitle(of: id) : "Sample \(sampleId)"), \(label): \(rest)"
    }

    /// What the last send left: conflicts, or what QBench turned down.
    var leftBySend: [String] {
        guard sendStatus != .sent, let last = sync.attempts.last(where: { $0["result"] != .string("refused") }) else { return [] }
        return ["errors", "conflicts"].flatMap { last[$0]?.array?.compactMap(\.string) ?? [] }.map(readable)
    }
}
