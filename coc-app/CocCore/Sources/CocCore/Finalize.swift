import Foundation

/// Why a COC can't be finalized yet.
public enum FinalizeProblem: Equatable, Sendable {
    case notSigned(SignatureRole)
    /// What was signed isn't what is filled in now, or the signature can't be checked: the file was changed outside the app.
    case brokenSignature(String)
    case unfinishedSamples([SampleID])
    /// Send would refuse it, for this reason.
    case cannotBeSent(String)
}

extension CocPackage {
    /// The required signatures that aren't there yet.
    public var missingSignatures: [SignatureRole] {
        document.lab.requiredSignatures.filter { !state.signatures.contains($0.rawValue) }
    }

    /// Everything that keeps the COC from being finalized. What Send would refuse is in it too: once finalized,
    /// nothing can be corrected.
    public var finalizeProblems: [FinalizeProblem] {
        var problems = missingSignatures.map(FinalizeProblem.notSigned) + brokenSignatures.map(FinalizeProblem.brokenSignature)
        let unfinished = sampleIDs.filter { !self.problems(of: $0).isEmpty }
        if unfinished.isEmpty {
            problems += Pusher.problems(of: self).map(FinalizeProblem.cannotBeSent)
        } else {
            problems.append(.unfinishedSamples(unfinished))
        }
        return problems
    }

    /// The order's form fields to remind of, because they are empty: all of them, or those a role signs for, without
    /// the signer's name, which signing fills in. The config says which may be blank.
    public func blankFields(for role: SignatureRole? = nil) -> [FormField] {
        guard let config else { return [] }
        let name = role.flatMap(config.nameField)?.id
        return config.form.sections.flatMap { section in
            section.fields.filter { field in
                !field.mayBeBlank && !field.readonly && field.id != name && isBlank(field)
                    && role.map(field.signers(in: section).contains) != false
            }
        }
    }

    private func isBlank(_ field: FormField) -> Bool {
        switch field.type {
        case .checkbox: false  // not ticked is an answer
        case .contact: chosenContact == nil && downloadedContact == nil && !document.order.customer.contacts.isEmpty
        default: value(field)?.trimmed.isEmpty != false
        }
    }

    /// From here on nothing can be changed. Does nothing when there are finalizeProblems; returns whether it is finalized.
    @discardableResult
    public mutating func finalize(at date: Date = Date()) -> Bool {
        guard state.status == .draft, finalizeProblems.isEmpty else { return false }
        let at = timestamp(date)
        state.status = .finalized
        state.finalizedAt = at
        state.audit.append(AuditEntry(at: at, .finalized))
        state.documentHash = currentDocumentHash  // last: it covers all of the above
        return true
    }
}
