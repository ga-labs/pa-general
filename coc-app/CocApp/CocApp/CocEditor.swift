import CocCore
import Foundation
import Observation

/// Editing one COC. Every edit goes into its audit and is saved right away, so nothing is lost if the app is killed.
@MainActor @Observable
final class CocEditor {
    private(set) var package: CocPackage
    /// Why the last edit isn't saved. It is still here, and saved with the next one.
    private(set) var problem: String?
    /// Whose signed fields may be changed: asked and answered. Their signature stays until something really changes.
    private(set) var unlocked: Set<SignatureRole> = []
    /// The file of a finalized COC was changed afterwards, not by this app.
    let wasChangedAfterFinalizing: Bool
    private let write: (CocPackage) throws -> Void

    init(_ package: CocPackage, write: @escaping (CocPackage) throws -> Void) {
        self.package = package
        self.write = write
        wasChangedAfterFinalizing = package.wasChangedAfterFinalizing
    }

    /// The first time it is opened goes into the audit.
    func open() {
        guard package.isEditable, package.state.audit.isEmpty else { return }
        package.state.audit.append(AuditEntry(.opened))
        save()
    }

    /// A finalized COC stays as it is. A signature for something that is changed is taken off.
    func update(_ edited: CocPackage) {
        guard package.isEditable, edited.state != package.state else { return }
        var edited = edited
        edited.void(package.signaturesVoided(by: edited))
        edited.recordChanges(since: package)
        package = edited
        save()
    }

    // MARK: signatures

    /// Of the roles whose signature covers something, those that keep it from being changed.
    func locks(_ roles: [SignatureRole]) -> [SignatureRole] {
        roles.filter { package.state.signatures.contains($0.rawValue) && !unlocked.contains($0) }
    }

    func unlock(_ roles: [SignatureRole]) { unlocked.formUnion(roles) }

    func sign(_ role: SignatureRole, name: String, imagePNG: String) {
        guard package.isEditable else { return }
        package.sign(role, name: name, imagePNG: imagePNG)
        unlocked.remove(role)
        save()
    }

    func removeSignature(_ role: SignatureRole) {
        guard package.isEditable else { return }
        package.void([role])
        unlocked.remove(role)
        save()
    }

    /// Only when nothing is missing: see finalizeProblems.
    func finalize() {
        guard package.finalize() else { return }
        unlocked = []
        save()
    }

    /// After a send: only what is remembered of it has changed.
    func adopt(_ sent: CocPackage) {
        guard sent.packageId == package.packageId, sent.state == package.state else { return }
        package = sent
        save()
    }

    // MARK: the archive

    func archive() {
        package.archive()
        save()
    }

    func putBack() {
        package.putBack()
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
