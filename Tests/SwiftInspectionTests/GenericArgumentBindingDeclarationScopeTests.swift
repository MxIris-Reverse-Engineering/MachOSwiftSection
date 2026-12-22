import Testing
import Demangling
@_spi(Internals) import SwiftInspection
import SwiftSectionTestingSupport

/// `GenericArgumentBinding.substituting(in:)` binds the type arguments of a
/// tree and leaves the declarations in it — an opaque type's defining
/// function, a local type's enclosing method, a constrained extension's
/// signature — as they are: their parameters are their own. A specialized
/// definition's field of such a type otherwise printed a declaration that
/// does not exist.
struct GenericArgumentBindingDeclarationScopeTests {
    @Test(arguments: GenericSubstitutionBoundaryShape.allCases)
    func leavesTheDeclarationAroundTheArgumentsAsItIs(shape: GenericSubstitutionBoundaryShape) throws {
        let tree = try shape.tree()
        let declaration = try #require(tree.descendant(at: shape.declarationPath))
        let binding = GenericArgumentBinding(argumentsByDepth: GenericSubstitutionBoundaryShape.argumentsByDepth)

        let substituted = binding.substituting(in: tree)

        let substitutedDeclaration = try #require(substituted.descendant(at: shape.declarationPath))
        #expect(substitutedDeclaration == declaration, "the declaration was rewritten into \(substitutedDeclaration.print(using: .default))")
        #expect(substituted.descendant(at: shape.substitutedArgumentPath)?.print(using: .default) == GenericSubstitutionBoundaryShape.substitutedArgumentText)
    }
}
