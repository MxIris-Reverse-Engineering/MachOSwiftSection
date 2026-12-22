@_spi(Support) @testable import SwiftDeclaration
@_spi(Support) @testable import SwiftIndexing
import Foundation
import Testing
import MachOKit
import OrderedCollections
@_spi(Internals) import SwiftSymbols
@testable import MachOSwiftSection
@testable import SwiftSectionTestingSupport
import SwiftSectionFixtureSupport

/// Pins the member storage of `TypeDefinition` and `ExtensionDefinition`
/// (RuntimeViewer's index-memory-slimming proposal): the members `index(in:)`
/// fills live in a box allocated on the first write of a non-empty value,
/// and reading or writing them through the definition behaves as the stored
/// properties they replaced did — empty until written, read back as written,
/// appended to and changed in place.
@Suite(.serialized)
final class DefinitionMemberStorageTests: MachOFileTests, @unchecked Sendable {
    override class var fileName: MachOFileName { .SwiftFixture }

    private func preparedIndexer() async throws -> SwiftDeclarationIndexer<MachOFile> {
        let indexer = SwiftDeclarationIndexer(in: machOFile)
        try await indexer.prepare()
        return indexer
    }

    private func allExtensionDefinitions(in indexer: SwiftDeclarationIndexer<MachOFile>) -> [ExtensionDefinition] {
        [indexer.typeExtensionDefinitions, indexer.protocolExtensionDefinitions, indexer.typeAliasExtensionDefinitions, indexer.conformanceExtensionDefinitions]
            .flatMap { $0.values.flatMap { $0 } }
    }

    private static func holdsAnyMember(_ typeDefinition: TypeDefinition) -> Bool {
        !typeDefinition.variables.isEmpty || !typeDefinition.functions.isEmpty || !typeDefinition.subscripts.isEmpty
            || !typeDefinition.staticVariables.isEmpty || !typeDefinition.staticFunctions.isEmpty || !typeDefinition.staticSubscripts.isEmpty
            || !typeDefinition.allocators.isEmpty || !typeDefinition.constructors.isEmpty || !typeDefinition.orderedMembers.isEmpty
            || typeDefinition.deallocatorSymbol != nil || typeDefinition.destructorSymbol != nil
    }

    private static func holdsAnyMember(_ extensionDefinition: ExtensionDefinition) -> Bool {
        !extensionDefinition.variables.isEmpty || !extensionDefinition.functions.isEmpty || !extensionDefinition.subscripts.isEmpty
            || !extensionDefinition.staticVariables.isEmpty || !extensionDefinition.staticFunctions.isEmpty || !extensionDefinition.staticSubscripts.isEmpty
            || !extensionDefinition.allocators.isEmpty || !extensionDefinition.constructors.isEmpty || !extensionDefinition.orderedMembers.isEmpty
            || !extensionDefinition.missingSymbolWitnesses.isEmpty || extensionDefinition.generatingMacro != nil || extensionDefinition.objcImplementation != nil
    }

    // MARK: - Allocation

    /// Storage exists exactly for the definitions given a member: by the
    /// indexer's own pass (the member-symbol scan fills some extensions
    /// before `index(in:)` runs on them) and by `index(in:)`. An extension
    /// only ever gains members, so one without any keeps no storage; a
    /// type's indexing may give it members and drop them again (the
    /// synthesized ones), which leaves the storage it allocated.
    @Test func indexingAllocatesStorageOnlyForDefinitionsWithMembers() async throws {
        let indexer = try await preparedIndexer()
        let typeDefinitions = Array(indexer.allTypeDefinitions.values)
        let extensionDefinitions = allExtensionDefinitions(in: indexer)
        try #require(!typeDefinitions.isEmpty)
        try #require(!extensionDefinitions.isEmpty)

        for typeDefinition in typeDefinitions where !typeDefinition.isIndexed {
            #expect(typeDefinition.hasAllocatedMemberStorageForTesting == Self.holdsAnyMember(typeDefinition), "\(typeDefinition.typeName.name)")
        }
        for extensionDefinition in extensionDefinitions {
            #expect(extensionDefinition.hasAllocatedMemberStorageForTesting == Self.holdsAnyMember(extensionDefinition), "\(extensionDefinition.extensionName.name)")
        }

        for typeDefinition in typeDefinitions {
            _ = try? typeDefinition.index(in: machOFile)
        }
        for extensionDefinition in extensionDefinitions {
            _ = try? extensionDefinition.index(in: machOFile)
        }

        var typeDefinitionsWithStorageCount = 0
        for typeDefinition in typeDefinitions {
            if Self.holdsAnyMember(typeDefinition) {
                #expect(typeDefinition.hasAllocatedMemberStorageForTesting, "\(typeDefinition.typeName.name)")
            }
            if typeDefinition.hasAllocatedMemberStorageForTesting {
                typeDefinitionsWithStorageCount += 1
            }
        }
        var extensionDefinitionsWithoutStorageCount = 0
        for extensionDefinition in extensionDefinitions {
            #expect(extensionDefinition.hasAllocatedMemberStorageForTesting == Self.holdsAnyMember(extensionDefinition), "\(extensionDefinition.extensionName.name)")
            if !extensionDefinition.hasAllocatedMemberStorageForTesting {
                extensionDefinitionsWithoutStorageCount += 1
            }
        }
        // Not vacuous: the fixture has both kinds of definition.
        #expect(typeDefinitionsWithStorageCount > 0)
        #expect(extensionDefinitionsWithoutStorageCount > 0)
    }

    // MARK: - Reading and writing

    @Test func typeDefinitionMembersReadAndWriteAsStoredProperties() async throws {
        let indexer = try await preparedIndexer()
        let source = try #require(indexer.allTypeDefinitions.values.first { typeDefinition in
            (try? typeDefinition.index(in: machOFile)) != nil && typeDefinition.functions.count >= 2 && !typeDefinition.variables.isEmpty
        })
        let definition = TypeDefinition(typeContextDescriptorWrapper: source.typeContextDescriptorWrapper, typeName: source.typeName, isSpecialized: false)

        // Empty until written; writing an empty value allocates nothing.
        #expect(!Self.holdsAnyMember(definition))
        definition.functions = []
        definition.variables.removeAll()
        definition.allocators.append(contentsOf: [])
        definition.orderedMembers = []
        definition.deallocatorSymbol = nil
        definition.destructorSymbol = nil
        #expect(!definition.hasAllocatedMemberStorageForTesting)
        #expect(definition.functions.isEmpty && definition.variables.isEmpty && definition.allocators.isEmpty)

        // Read back as written.
        definition.functions = source.functions
        #expect(definition.hasAllocatedMemberStorageForTesting)
        #expect(definition.functions.map(\.name) == source.functions.map(\.name))

        // Appended to, through the property.
        definition.variables.append(contentsOf: source.variables)
        definition.functions.append(source.functions[0])
        #expect(definition.variables.map(\.name) == source.variables.map(\.name))
        #expect(definition.functions.map(\.name) == source.functions.map(\.name) + [source.functions[0].name])

        // Changed in place, element by element.
        let originalIsFinal = definition.variables[0].isFinal
        definition.variables[0].isFinal.toggle()
        #expect(definition.variables[0].isFinal == !originalIsFinal)
        #expect(source.variables[0].isFinal == originalIsFinal)

        // Removed again; the members stay empty.
        definition.functions.removeAll()
        #expect(definition.functions.isEmpty)
        #expect(definition.variables.count == source.variables.count)

        // The two symbols.
        let deallocatorSymbol = try #require(source.functions.first?.symbol)
        definition.deallocatorSymbol = deallocatorSymbol
        #expect(definition.deallocatorSymbol?.name == deallocatorSymbol.name)
        #expect(definition.hasDeallocator)
        definition.deallocatorSymbol = nil
        #expect(!definition.hasDeallocator)
        #expect(definition.destructorSymbol == nil)
    }

    @Test func extensionDefinitionMembersReadAndWriteAsStoredProperties() async throws {
        let indexer = try await preparedIndexer()
        let source = try #require(allExtensionDefinitions(in: indexer).first { extensionDefinition in
            (try? extensionDefinition.index(in: machOFile)) != nil && !extensionDefinition.functions.isEmpty
        })
        let definition = ExtensionDefinition(extensionName: source.extensionName, genericSignature: source.genericSignature)

        #expect(!Self.holdsAnyMember(definition))
        #expect(!definition.hasMembers)
        definition.functions = []
        definition.missingSymbolWitnesses.removeAll()
        definition.orderedMembers.append(contentsOf: [])
        definition.generatingMacro = nil
        definition.objcImplementation = nil
        #expect(!definition.hasAllocatedMemberStorageForTesting)

        definition.functions.append(contentsOf: source.functions)
        #expect(definition.hasAllocatedMemberStorageForTesting)
        #expect(definition.functions.map(\.name) == source.functions.map(\.name))
        #expect(definition.hasMembers)

        let originalIsFinal = definition.functions[0].isFinal
        definition.functions[0].isFinal.toggle()
        #expect(definition.functions[0].isFinal == !originalIsFinal)
        #expect(source.functions[0].isFinal == originalIsFinal)

        definition.generatingMacro = .observable
        #expect(definition.generatingMacro == .observable)
        definition.generatingMacro = nil
        #expect(definition.generatingMacro == nil)
    }

    /// Merging two producers' blocks appends one's members to the other's,
    /// as it did with stored arrays, whether or not the receiver had storage
    /// yet.
    @Test func absorbingMembersAppendsThem() async throws {
        let indexer = try await preparedIndexer()
        let source = try #require(allExtensionDefinitions(in: indexer).first { extensionDefinition in
            (try? extensionDefinition.index(in: machOFile)) != nil && !extensionDefinition.functions.isEmpty
        })
        let receiver = ExtensionDefinition(extensionName: source.extensionName, genericSignature: source.genericSignature)
        let emptyDonor = ExtensionDefinition(extensionName: source.extensionName, genericSignature: source.genericSignature)

        receiver.absorbMembers(of: emptyDonor)
        #expect(!Self.holdsAnyMember(receiver))

        receiver.absorbMembers(of: source)
        #expect(receiver.functions.map(\.name) == source.functions.map(\.name))
        #expect(receiver.variables.map(\.name) == source.variables.map(\.name))
        #expect(!receiver.orderedMembers.isEmpty)
        #expect(receiver.orderedMembers.count == OrderedMember.allMembers(from: receiver).count)

        receiver.absorbMembers(of: source)
        #expect(receiver.functions.map(\.name) == source.functions.map(\.name) + source.functions.map(\.name))
    }
}
