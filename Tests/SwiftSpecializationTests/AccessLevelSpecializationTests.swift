@_spi(Support) @testable import SwiftSpecialization
@_spi(Support) @testable import SwiftDeclaration
@_spi(Support) @testable import SwiftIndexing
import Demangling
import MachOKit
import OrderedCollections
import SwiftInspection
@testable import SwiftSectionTestingSupport
import Testing

/// A specialization's stored properties have the levels of the generic type's
/// (evolution proposal `access-level-recovery`): no symbol carries the
/// instantiation's name to read them from.
@Suite(.serialized, ExclusiveImageAccess(AccessLevelFixture.moduleName))
struct AccessLevelSpecializationTests {
    @Test func aSpecializationKeepsTheLevelsOfTheGenericType() async throws {
        for build in [AccessLevelFixture.Build.resilient, .stripped, .strippedNonresilient] {
            let machO = try AccessLevelFixture.machOFile(build)
            let indexer = SwiftDeclarationIndexer(in: machO)
            try await indexer.prepare()
            let definition = try #require(indexer.allTypeDefinitions.values.first { $0.typeName.declaredNameForTesting == "PublicBox" })
            let specializer = GenericSpecializer(indexer: indexer)
            let request = try specializer.makeRequest(for: definition.typeContextDescriptorWrapper)
            let result = try specializer.specialize(request, with: ["A": .metatype(Int.self)])
            let specialized = try await definition.specialize(with: result, derivingNestedSpecializationsWith: specializer, in: machO)
            try definition.index(in: machO)
            try specialized.index(in: machO)

            #expect(specialized.typeName.name(using: .default) == "AccessLevelFixture.PublicBox<Swift.Int>", "\(build)")
            #expect(specialized.accessLevel == .public, "\(build)")
            #expect(specialized.fields.map(\.name) == ["publicValue", "internalValue", "publicInternalSetValue"], "\(build)")
            #expect(specialized.fields.map(\.accessLevel) == [.public, build == .resilient ? .internal : .nonpublic, .public], "\(build)")
            #expect(specialized.fields.map(\.accessLevel) == definition.fields.map(\.accessLevel), "\(build)")
            #expect(specialized.fields.map(\.setterAccessLevel) == [nil, nil, .nonpublic], "\(build)")
        }
    }
}
