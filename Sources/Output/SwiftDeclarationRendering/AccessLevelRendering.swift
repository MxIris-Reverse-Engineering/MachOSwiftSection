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
}

extension StructuredComment {
    /// `// access: not public (exact level unknown)`, above a declaration
    /// whose level no keyword spells (evolution proposal
    /// `access-level-recovery`).
    package static let nonpublicAccess = line([.label("access"), .separator(": "), .value("not public"), .separator(" ("), .text("exact level unknown"), .separator(")")])

    /// `// setter: not public`, above a public property whose setter is not.
    package static let nonpublicSetter = line([.label("setter"), .separator(": "), .value("not public")])

    /// `// access: public (property descriptor)`: the dump's line, which says
    /// what the level was read from.
    package static func access(_ answer: AccessLevelRecovery.Answer) -> Self {
        line([.label("access"), .separator(": "), .value(answer.level.dumpDescription), .separator(" ("), .text(answer.evidence.dumpDescription), .separator(")")])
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
