import Testing
@_spi(Internals) import Demangling
@testable import SwiftInspection
@_spi(Internals) import SwiftSymbols

/// Every symbol an override or method descriptor may point at joins the
/// member's own, whatever the compiler wrapped around its name.
struct OverrideMemberJoinKeyTests {
    private static let asyncMember = "$s9InternalO9MergedSubC5thirdyS2iYaF"
    private static let asyncThunk = "$s9InternalO9MergedSubC5thirdyS2iYaFAA7MergingCADySixYaFTV"

    private func joinKey(of name: String) throws -> StructuralNodeReferenceKey {
        OverrideSymbolMatcher.memberJoinKey(for: NodeReference(interning: try demangleAsNode(name)))
    }

    @Test(arguments: [
        asyncMember + "Tu",
        asyncMember + "Tm",
        asyncMember + "TmTu",
        asyncThunk,
        asyncThunk + "Tu",
        asyncThunk + "Tm",
        asyncThunk + "TmTu",
    ])
    func aWrappedNameJoinsTheMember(name: String) throws {
        #expect(try joinKey(of: name) == joinKey(of: Self.asyncMember))
    }

    /// The code after an `await` is part of the member, not the member.
    @Test(arguments: [asyncMember + "TY0_", asyncThunk + "TY0_"])
    func aPartOfAMemberDoesNot(name: String) throws {
        #expect(try joinKey(of: name) != joinKey(of: Self.asyncMember))
    }
}
