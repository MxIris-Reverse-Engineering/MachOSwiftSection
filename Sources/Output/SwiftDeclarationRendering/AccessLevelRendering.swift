import Semantic
import SwiftInspection

extension RecoveredAccessLevel {
    /// The keyword that spells the level; `nil` for one that no keyword does,
    /// which ``comment`` tells instead.
    package var keyword: Keyword.Swift? {
        switch self {
        case .public: .public
        case .internal: .internal
        case .fileprivate: .fileprivate
        case .nonpublic, .limitedByEnclosingDeclaration, .undetermined: nil
        }
    }

    /// The line above a declaration whose level no keyword spells; `nil` for
    /// a level that ``keyword`` does.
    package var comment: StructuredComment? {
        switch self {
        case .public, .internal, .fileprivate: nil
        case .nonpublic: .nonpublicAccess
        case .limitedByEnclosingDeclaration: .accessLimitedByEnclosingDeclaration
        case .undetermined: .undeterminedAccess
        }
    }
}

extension StructuredComment {
    /// `// access: not public (exact level unknown)`, above a declaration
    /// whose level no keyword spells (evolution proposal
    /// `access-level-recovery`).
    package static let nonpublicAccess = line([.label("access"), .separator(": "), .value("not public"), .separator(" ("), .text("exact level unknown"), .separator(")")])

    /// `// access: limited by the enclosing declaration`, above a declaration
    /// inside a private or local type, whose own level the binary does not
    /// record.
    package static let accessLimitedByEnclosingDeclaration = line([.label("access"), .separator(": "), .value("limited by the enclosing declaration")])

    /// `// access: unknown`, above a declaration whose level nothing in the
    /// binary tells. Without a line or a keyword, a declaration takes none.
    package static let undeterminedAccess = line([.label("access"), .separator(": "), .value("unknown")])

    /// `// setter: not public`, above a public property whose setter is not.
    package static let nonpublicSetter = line([.label("setter"), .separator(": "), .value("not public")])

    /// `// access: public (property descriptor)`: the dump's line, which says
    /// what the level was read from, where it was read from anything.
    package static func access(_ answer: AccessLevelRecovery.Answer) -> Self {
        guard let evidence = answer.evidence else { return answer.level.comment ?? .undeterminedAccess }
        return line([.label("access"), .separator(": "), .value(answer.level.dumpDescription), .separator(" ("), .text(evidence.dumpDescription), .separator(")")])
    }
}

extension RecoveredAccessLevel {
    fileprivate var dumpDescription: String {
        keyword?.rawValue ?? "not public"
    }
}

extension AccessLevelEvidence {
    fileprivate var dumpDescription: String {
        switch self {
        case .privateDiscriminator: "private discriminator"
        case .propertyDescriptor: "property descriptor"
        case .methodDescriptor: "method descriptor"
        case .exportedSymbol: "exported symbol"
        case .symbolNotExported: "symbol not exported"
        case .noAccessorSymbol: "no accessor symbol"
        }
    }
}
