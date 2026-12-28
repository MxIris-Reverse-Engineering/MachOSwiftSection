import SwiftSymbols

/// The keys that tell the members of a definition apart (evolution proposal
/// `member-addresses-and-type-interface`).
///
/// The printer marks each member's text with its key
/// (`SwiftDeclarationPrintConfiguration.marksMembers`), and the member list
/// (`SwiftInterfaceMember.identifier`) carries the same ones. Both take them
/// here, so a key read in one is found in the other.
package enum MemberIdentifier {
    /// The mangled name of the member's first symbol — a property's or
    /// subscript's first accessor.
    package static func identifier(of member: OrderedMember) -> String {
        switch member {
        case .allocator(let function), .function(let function):
            identifier(of: function)
        case .variable(let variable):
            identifier(ofAccessors: variable.accessors) ?? identifier(ofFieldNamed: variable.name)
        case .subscript(let subscriptDefinition):
            identifier(ofAccessors: subscriptDefinition.accessors) ?? "subscript"
        }
    }

    package static func identifier(of function: FunctionDefinition) -> String {
        function.symbol.name
    }

    /// A stored property or an enum case, which need no symbol to be
    /// declared.
    package static func identifier(ofFieldNamed name: String) -> String {
        "field:\(name)"
    }

    /// An associated type of a protocol, or the type a conformance gives it.
    package static func identifier(ofAssociatedTypeNamed name: String) -> String {
        "associatedtype:\(name)"
    }

    /// A requirement of an `@objc` protocol, which has no Swift symbol.
    package static func identifier(of requirement: ObjCProtocolRequirementDefinition) -> String {
        "requirement:\(requirement.isClassMember ? "+" : "-")\(requirement.selector)"
    }

    package static let deinitializer = "deinit"

    private static func identifier(ofAccessors accessors: [Accessor]) -> String? {
        (accessors.first { $0.kind != .none } ?? accessors.first)?.symbol.name
    }
}
