import OrderedCollections

/// Renders an `ABIDiff` into a plain-text, `git`-style report:
/// `+` added, `-` removed, `~` modified. A pure `ABIDiff -> String` function —
/// it reads only the names and signatures already on the diff, so it needs no
/// model and no Mach-O.
///
/// This is the lightweight summary renderer. TODO(P2): a structure-driven
/// rendering that reprints the full before/after declarations via
/// `SwiftPrinting` for a true interface-level `+`/`-` diff.
public struct ABIDiffReporter: Sendable {
    public init() {}

    public func report(_ diff: ABIDiff) -> String {
        var sections: [String] = []
        appendContainerSection(&sections, "Types", diff.types)
        appendContainerSection(&sections, "Protocols", diff.protocols)
        appendContainerSection(&sections, "Type extensions", diff.typeExtensions)
        appendContainerSection(&sections, "Protocol extensions", diff.protocolExtensions)
        appendContainerSection(&sections, "Type-alias extensions", diff.typeAliasExtensions)
        appendContainerSection(&sections, "Conformance extensions", diff.conformanceExtensions)
        appendMemberSection(&sections, "Global variables", diff.globalVariables)
        appendMemberSection(&sections, "Global functions", diff.globalFunctions)

        var report = sections.isEmpty ? "No ABI changes." : sections.joined(separator: "\n\n")
        if let unrecordedFactsSection = describeUnrecordedFacts(of: diff) {
            report += "\n\n" + unrecordedFactsSection
        }
        if let unobservableDeclarations = diff.unobservableDeclarations, !unobservableDeclarations.isEmpty {
            report += "\n\n" + unobservableSection(unobservableDeclarations)
        }
        if let diagnostics = diff.diagnostics, !diagnostics.isEmpty {
            report += "\n\n" + warningsSection(diagnostics)
        }
        return report
    }

    /// What the metadata of either side leaves out (evolution proposal
    /// `legacy-swift-metadata`), said even when nothing is listed as not
    /// observable: a type or a `where` clause that is not recorded leaves no
    /// other trace than the change that is not reported.
    private func describeUnrecordedFacts(of diff: ABIDiff) -> String? {
        var lines: [String] = []
        for side in [UnobservableDeclaration.Side.old, .new] {
            let unrecordedFacts = side == .old ? diff.oldUnrecordedFacts : diff.newUnrecordedFacts
            guard let missingFacts = unrecordedFacts?.missingFromComparisons else { continue }
            lines.append("The Swift metadata of the \(side.rawValue) side does not record \(missingFacts); a difference that comes from that alone is not a change.")
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// What one side could not show (evolution proposals
    /// `evolution-unobservable-presence` and `legacy-swift-metadata`), one
    /// block per side and reason: neither removed nor added, so never part of
    /// the verdict.
    private func unobservableSection(_ unobservableDeclarations: [UnobservableDeclaration]) -> String {
        var declarationsByHeading: OrderedDictionary<String, [UnobservableDeclaration]> = [:]
        for side in [UnobservableDeclaration.Side.old, .new] {
            for declaration in unobservableDeclarations where declaration.side == side {
                declarationsByHeading["Not observable on the \(side.rawValue) side — \(reason(for: declaration)), so these are neither removed nor added:", default: []].append(declaration)
            }
        }
        return declarationsByHeading.map { heading, declarations in
            let lines = declarations.map { declaration in
                declaration.memberKind == nil ? "  \(declaration.signature) (the whole container)" : "  \(declaration.signature)"
            }
            return ([heading] + lines).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    /// Why the side `declaration` is missing from could not show it.
    private func reason(for declaration: UnobservableDeclaration) -> String {
        guard let unrecordedFacts = declaration.unrecordedFacts else {
            return "it carries no local Swift symbols"
        }
        // These three are told by something the side has that may be the
        // declaration, whichever side's metadata it is that leaves them out.
        if unrecordedFacts.contains(.enclosingTypes) {
            return "it has types of the same name, and which one it is takes what private types are declared in, which is not recorded"
        } else if unrecordedFacts.contains(.genericRequirements) {
            return "it has the same declaration with other where clauses, which are not recorded"
        } else if unrecordedFacts.contains(.requirementNames) {
            return "it has a requirement in the same place of the witness table, and whether it is this one takes the names of both, which are not recorded"
        } else {
            return "its Swift metadata does not record \(unrecordedFacts.missingFromComparisons ?? "them")"
        }
    }

    /// Diagnostics surfaced so the verdict is never quietly weaker than it
    /// looks: a collision-dropped record was not compared (see
    /// `ABIKeyCollision`), and a remangle-fallback key can flip identity
    /// across toolchains (see `ABIRemangleFallback`).
    private func warningsSection(_ diagnostics: ABIDiffDiagnostics) -> String {
        var lines: [String] = []
        if !diagnostics.oldSideKeyCollisions.isEmpty || !diagnostics.newSideKeyCollisions.isEmpty {
            lines.append("Warnings — identity-key collisions (first record kept, later ones not compared):")
            for (sideName, collisions) in [("old", diagnostics.oldSideKeyCollisions), ("new", diagnostics.newSideKeyCollisions)] {
                for collision in collisions {
                    lines.append("  \(sideName) · \(collisionLine(collision))")
                }
            }
        }
        if !diagnostics.oldSideRemangleFallbacks.isEmpty || !diagnostics.newSideRemangleFallbacks.isEmpty {
            if !lines.isEmpty { lines.append("") }
            lines.append("Warnings — remangle-fallback keys (print-derived identity; removed+added may be an identity flip across toolchains):")
            for (sideName, fallbacks) in [("old", diagnostics.oldSideRemangleFallbacks), ("new", diagnostics.newSideRemangleFallbacks)] {
                for fallback in fallbacks {
                    let scope = fallback.containerName.map { "\($0) · " } ?? ""
                    lines.append("  \(sideName) · \(scope)\(fallback.signature)")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    private func collisionLine(_ collision: ABIKeyCollision) -> String {
        let scope = collision.containerName.map { "\($0) · " } ?? ""
        return scope + "dropped: " + collision.droppedRecordDescriptions.joined(separator: ", ")
    }

    // MARK: - Sections

    private func appendContainerSection(_ sections: inout [String], _ title: String, _ changes: [ContainerChange]) {
        guard !changes.isEmpty else { return }
        var lines = ["\(title):"]
        for change in changes {
            lines.append("  \(sigil(change.status)) \(change.name)")
            for memberChange in change.memberChanges {
                lines.append("      \(memberLine(memberChange))")
            }
        }
        sections.append(lines.joined(separator: "\n"))
    }

    private func appendMemberSection(_ sections: inout [String], _ title: String, _ changes: [MemberChange]) {
        guard !changes.isEmpty else { return }
        var lines = ["\(title):"]
        for change in changes {
            lines.append("  \(memberLine(change))")
        }
        sections.append(lines.joined(separator: "\n"))
    }

    // MARK: - Lines

    private func memberLine(_ change: MemberChange) -> String {
        let detail: String
        switch change.status {
        case .added:
            detail = change.newSignature ?? change.key.display
        case .removed:
            detail = change.oldSignature ?? change.key.display
        case .modified:
            detail = "\(change.oldSignature ?? change.key.display) → \(change.newSignature ?? change.key.display)"
        }
        return "\(sigil(change.status)) \(detail)"
    }

    private func sigil(_ status: ChangeStatus) -> String {
        switch status {
        case .added: return "+"
        case .removed: return "-"
        case .modified: return "~"
        }
    }
}

private extension ABIKey {
    /// A human-ish fallback when a change carries no signature string.
    var display: String {
        switch self {
        case .mangled(let value): return value
        case .printed(let value): return value
        }
    }
}
