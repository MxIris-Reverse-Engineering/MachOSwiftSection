import Testing
@_spi(Internals) import Demangling
@_spi(Support) @testable import SwiftDeclaration
import SwiftSectionTestingSupport

/// The wrapped-property recovery substitutes a wrapper's arguments into its
/// `wrappedValue` type and leaves the declarations in that type — an opaque
/// type's defining function, a local type's enclosing method, a constrained
/// extension's signature — as they are. Their parameters are their own: one
/// of depth 1 is not an unbound parameter of the wrapper (which gives up on
/// the whole type), and one of depth 0 is not the wrapper's argument.
struct WrappedPropertySubstitutionScopeTests {
    @Test(arguments: GenericSubstitutionBoundaryShape.allCases)
    func leavesTheDeclarationAroundTheArgumentsAsItIs(shape: GenericSubstitutionBoundaryShape) throws {
        let tree = try shape.tree()
        let declaration = try #require(tree.descendant(at: shape.declarationPath))
        let boundWrapperTypeNode = Node.create(kind: .type, children: [Node.create(kind: .boundGenericStructure, children: [
            Node.create(kind: .type, children: [Node.create(kind: .structure, children: [
                Node.create(kind: .module, contents: .text("Probe")),
                Node.create(kind: .identifier, contents: .text("Wrapper")),
            ])]),
            Node.create(kind: .typeList, children: GenericSubstitutionBoundaryShape.argumentsByDepth[0]),
        ])])

        let substituted = try #require(WrappedPropertyRecovery.substitutingGenericArguments(ofBoundType: boundWrapperTypeNode, into: tree))

        let substitutedDeclaration = try #require(substituted.descendant(at: shape.declarationPath))
        #expect(substitutedDeclaration == declaration, "the declaration was rewritten into \(substitutedDeclaration.print(using: .default))")
        #expect(substituted.descendant(at: shape.substitutedArgumentPath)?.print(using: .default) == GenericSubstitutionBoundaryShape.substitutedArgumentText)
    }
}
