@_spi(Support) @testable import SwiftSpecialization
@_spi(Support) @testable import SwiftDeclaration
@_spi(Support) @testable import SwiftIndexing
import Testing
import MachOKit
import Demangling
@testable import MachOSwiftSection
import SwiftSectionTestingSupport

/// The image's symbols declare the members of the generic type, in terms of
/// its parameters: `init(first: A, second: B, count: Int)` says nothing about
/// `PairBox<Int, String>`. A specialization named by its arguments has its
/// header and stored properties and none of those members.
///
/// That used to follow from the name alone, which no symbol spells with the
/// arguments. Once the index matched a type's symbols by declaration (evolution
/// proposal `members-of-types-in-constrained-extensions`), leaving arguments
/// out, it had to be said.
@Suite(.serialized)
struct SpecializedDefinitionMembersTests {
    private static let arguments: SpecializationSelection = ["A": .metatype(Int.self), "B": .metatype(String.self)]

    private static func memberNames(of definition: TypeDefinition) -> [String] {
        (definition.allocators + definition.constructors + definition.functions + definition.staticFunctions).map(\.name)
            + (definition.variables + definition.staticVariables).map(\.name)
    }

    @Test func anOfflineSpecializationTakesNoMemberOfTheGenericType() async throws {
        let indexer = try await GenericSpecializationFixtureIndexers.shared.offline()
        let definition = try GenericSpecializationFixtureIndexers.typeDefinition(named: "PairBox", in: indexer)
        try definition.index(in: indexer.machO)
        try #require(!definition.allocators.isEmpty, "the generic type has no initializer to tell apart")

        let specializer = GenericSpecializer(indexer: indexer)
        let request = try specializer.makeRequest(for: definition.typeContextDescriptorWrapper)
        let specialized = try await definition.specialize(with: try specializer.specialize(request, with: Self.arguments), in: indexer.machO)
        try specialized.index(in: indexer.machO)

        #expect(Self.memberNames(of: specialized).isEmpty, "\(Self.memberNames(of: specialized))")
        #expect(specialized.fields.map(\.name) == ["first", "second", "count"])
    }

    @Test func aRuntimeSpecializationTakesNoMemberOfTheGenericType() async throws {
        let indexer = try await GenericSpecializationFixtureIndexers.shared.runtime()
        let definition = try GenericSpecializationFixtureIndexers.typeDefinition(named: "PairBox", in: indexer)
        let specializer = GenericSpecializer(indexer: indexer)
        let request = try specializer.makeRequest(for: definition.typeContextDescriptorWrapper)
        let result = try specializer.specialize(request, with: Self.arguments)

        let specialized = try await definition.specialize(
            with: result,
            typeArgumentNodes: [try await demangleAsNode("Si", isType: true), try await demangleAsNode("SS", isType: true)],
            in: indexer.machO
        )
        try specialized.index(in: indexer.machO)
        #expect(Self.memberNames(of: specialized).isEmpty, "\(Self.memberNames(of: specialized))")
        #expect(specialized.fields.map(\.name) == ["first", "second", "count"])

        // Without the arguments' names the definition keeps the generic type's
        // own, and with it the members.
        let unnamed = try await definition.specialize(with: result, in: indexer.machO)
        try unnamed.index(in: indexer.machO)
        #expect(!unnamed.allocators.isEmpty)
    }

    /// A nested type that declares no parameter is named by its parent's:
    /// `NestedHost<Swift.Int>.Plain`.
    @Test func aNestedTypeOfASpecializationTakesNoMemberEither() async throws {
        let indexer = try await GenericSpecializationFixtureIndexers.shared.offline()
        let definition = try GenericSpecializationFixtureIndexers.typeDefinition(named: "NestedHost", in: indexer)
        let specializer = GenericSpecializer(indexer: indexer)
        let request = try specializer.makeRequest(for: definition.typeContextDescriptorWrapper)
        let specialized = try await definition.specialize(
            with: try specializer.specialize(request, with: ["A": .metatype(Int.self)]),
            derivingNestedSpecializationsWith: specializer,
            in: indexer.machO
        )
        let plain = try #require(specialized.typeChildren.first { $0.typeName.name(using: .default).hasSuffix("NestedHost<Swift.Int>.Plain") })
        try plain.index(in: indexer.machO)
        #expect(Self.memberNames(of: plain).isEmpty, "\(Self.memberNames(of: plain))")
    }
}
