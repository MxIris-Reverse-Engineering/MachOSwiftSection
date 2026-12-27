import Testing
import Demangling
@testable import SwiftLayout
import SwiftSectionTestingSupport

/// The static layout engine's substitution binds the type arguments of a
/// field's type and leaves the declarations in it — an opaque type's
/// defining function, a local type's enclosing method, a constrained
/// extension's signature — as they are: their parameters are their own, and
/// a declaration rewritten with the instantiation's arguments names one no
/// image has.
struct GenericArgumentEnvironmentDeclarationScopeTests {
    @Test(arguments: GenericSubstitutionBoundaryShape.allCases)
    func leavesTheDeclarationAroundTheArgumentsAsItIs(shape: GenericSubstitutionBoundaryShape) throws {
        let tree = try shape.tree()
        let declaration = try #require(tree.descendant(at: shape.declarationPath))
        var substitutions: [GenericParameterKey: Node] = [:]
        for (depth, arguments) in GenericSubstitutionBoundaryShape.argumentsByDepth.enumerated() {
            for (index, argument) in arguments.enumerated() {
                substitutions[GenericParameterKey(depth: UInt64(depth), index: UInt64(index))] = try #require(argument.firstChild)
            }
        }
        let environment = GenericArgumentEnvironment(substitutions: substitutions)

        let substituted = environment.substituting(in: tree)

        let substitutedDeclaration = try #require(substituted.descendant(at: shape.declarationPath))
        #expect(substitutedDeclaration == declaration, "the declaration was rewritten into \(substitutedDeclaration.print(using: .default))")
        #expect(substituted.descendant(at: shape.substitutedArgumentPath)?.print(using: .default) == GenericSubstitutionBoundaryShape.substitutedArgumentText)
    }

    /// Marking an argument's metatypes thick stops at the same declarations: the
    /// `Value.Type` here is a parameter of the function declaring the local type,
    /// whose spelling is what the type is looked up by.
    @Test func markingMetatypesLeavesTheFunctionDeclaringALocalTypeAsItIs() throws {
        let localType = try demangleAsNode("1M6decodeyyxmlF5LocalL_V", isType: true)
        #expect(localType.print(using: .default) == "Local #1 in M.decode<A>(A.Type) -> ()")
        #expect(GenericArgumentEnvironment.markingMetatypesThick(in: localType) == localType)
    }
}
