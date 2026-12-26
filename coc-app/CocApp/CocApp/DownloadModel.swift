import CocCore
import Foundation
import Observation

/// Downloading one order: typed, found, confirmed, and only then saved.
@MainActor @Observable
final class DownloadModel {
    enum Step: Equatable {
        case typing
        /// This iPad already has the order.
        case alreadyHere(CocPackage)
        case downloading
        /// "Is this the right order?" With the last COC that was already sent for it, unless `alreadyHere` told of it.
        case confirming(CocPackage, submitted: SubmittedCOC?)
    }

    /// An order, and the COCs that were already sent for it, newest first.
    struct Downloaded: Sendable {
        let package: CocPackage
        var submitted: [SubmittedCOC] = []
    }

    typealias Download = @Sendable (_ order: OrderReference, _ location: String) async throws -> Downloaded

    private(set) var step = Step.typing
    private(set) var problem: String?
    var typed = ""
    var location: String

    private let library: CocLibrary
    private let download: Download
    private var task: Task<Void, Never>?

    init(library: CocLibrary, location: String, download: @escaping Download) {
        self.library = library
        self.location = location
        self.download = download
    }

    /// Opens the saved copy if there is one; that works without a connection. Otherwise downloads.
    func find() {
        guard step != .downloading else { return }
        problem = nil
        guard let order = OrderReference(typed: typed) else {
            problem = "Type the order number, like 17302, or the whole order id, like VGCC17302."
            return
        }
        guard let copy = library.newestCopy(ofOrder: order.id, location: location) else { return fetch() }
        do {
            try order.check(copy.document.order)
            step = .alreadyHere(copy)
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Downloads, also when there is a copy already. That one stays as it is.
    func fetch() {
        guard step != .downloading, let order = OrderReference(typed: typed) else { return }
        problem = nil
        step = .downloading
        task = Task {
            do {
                let result = try await download(order, location)
                guard !Task.isCancelled else { return }
                let known = Set(library.sentCopies(ofOrder: order.id, location: location).compactMap(\.sync.pdf?.fileName))
                step = .confirming(result.package, submitted: result.submitted.first { !known.contains($0.fileName) })
            } catch {
                guard !Task.isCancelled else { return }
                problem = explain(error, order: order)
                step = .typing
            }
        }
    }

    /// When the order was last sent from this iPad, if one of its copies was.
    func lastSent(_ package: CocPackage) -> Date? {
        library.sentCopies(ofOrder: package.document.order.id, location: package.location).first?.sentAt
    }

    /// Saves the confirmed order. Returns its package id, or nil if it couldn't be saved.
    func confirm() -> String? {
        guard case .confirming(let package, _) = step else { return nil }
        do {
            try library.save(package)
            return package.packageId
        } catch {
            problem = "The order could not be saved on this iPad. \(error.localizedDescription)"
            return nil
        }
    }

    /// Back to the order number; nothing is saved.
    func back() {
        task?.cancel()
        task = nil
        problem = nil
        step = .typing
    }

    /// Waits for the download, if there is one.
    func finished() async { await task?.value }

    private func explain(_ error: any Error, order: OrderReference) -> String {
        if error is ModelError {
            return "This order, or the form for \(location.uppercased()), can't be read by the app. Tell the admin: \(error)"
        }
        guard let error = error as? QBenchError else { return error.localizedDescription }
        if error.code == .qbenchRejected, error.status == 404 {
            return "There is no order \(order.id) in QBench at \(location.uppercased())."
        }
        return error.explanation
    }
}

extension QBenchError {
    /// For the person holding the iPad: what happened, and what to do.
    var explanation: String {
        switch (code, status) {
        case (.deviceBlocked, _): "This iPad has been blocked. Ask the admin."
        case (.deviceUnknown, _): "This iPad's enrollment is no longer known. Ask the admin for a new code."
        case (.locationNotAllowed, _): "This iPad is not allowed to use this location. Ask the admin."
        case (.noConfig, _): "This location has not been set up yet. Ask the admin."
        case (_, nil): "There was no answer. Check the internet connection and try again."
        case (_, 429): "Too many requests. Wait a minute, then try again."
        case (_, (500...)?): "QBench can't be reached right now. Try again in a few minutes."
        default: message
        }
    }
}
