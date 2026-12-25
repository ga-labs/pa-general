import CocCore
import Foundation
import Observation

/// Editing one COC. Every edit goes into its audit and is saved right away, so nothing is lost if the app is killed.
@MainActor @Observable
final class CocEditor {
    private(set) var package: CocPackage
    /// Why the last edit isn't saved. It is still here, and saved with the next one.
    private(set) var problem: String?
    private let write: (CocPackage) throws -> Void

    init(_ package: CocPackage, write: @escaping (CocPackage) throws -> Void) {
        self.package = package
        self.write = write
    }

    /// The first time it is opened goes into the audit.
    func open() {
        guard package.isEditable, package.state.audit.isEmpty else { return }
        package.state.audit.append(AuditEntry(.opened))
        save()
    }

    /// A finalized COC stays as it is.
    func update(_ edited: CocPackage) {
        guard package.isEditable, edited.state != package.state else { return }
        var edited = edited
        edited.recordChanges(since: package)
        package = edited
        save()
    }

    func save() {
        do {
            try write(package)
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }
}
