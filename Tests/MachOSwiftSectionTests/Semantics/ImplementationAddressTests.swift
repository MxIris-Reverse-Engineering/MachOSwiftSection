import Foundation
import Testing
import MachOKit
import MachOFoundation
@testable import MachOSwiftSection
import SwiftInspection
import SwiftSymbols
@testable import SwiftSectionTestingSupport
import SwiftSectionFixtureSupport

/// Where an implementation pointer leads. The ABI layer reports an
/// implementation as an offset (`implementationOffset`, pure relative-pointer
/// arithmetic) and, through a reading context, as an address; for a Mach-O
/// context the two must be the same location. Symbol attribution lives one
/// layer up and must answer for exactly that offset.
@Suite
final class ImplementationAddressTests: MachOSwiftSectionFixtureTests, @unchecked Sendable {
    private func firstMethods() throws -> (file: MethodDescriptor, image: MethodDescriptor) {
        let fileClass = try Class(descriptor: SemanticFixtureSubjects.classDescriptor(named: "ClassTest", in: machOFile), in: fileContext)
        let imageClass = try Class(descriptor: SemanticFixtureSubjects.classDescriptor(named: "ClassTest", in: machOImage), in: imageContext)
        return (try required(fileClass.methodDescriptors.first), try required(imageClass.methodDescriptors.first))
    }

    // MARK: - Method descriptors

    /// Its predecessor, `implementationSymbols(in: context)`, had no symbol
    /// service to consult and read the implementation's machine code as a
    /// `Symbols` value — its `offset` came back as the first eight code
    /// bytes. This equality is what that leg could never satisfy.
    @Test func aMethodsImplementationAddressIsItsImplementationOffset() throws {
        let methods = try firstMethods()
        #expect(methods.file.implementationOffset != nil)
        #expect(try methods.file.implementationAddress(in: fileContext) == methods.file.implementationOffset)
        #expect(try methods.image.implementationAddress(in: imageContext) == methods.image.implementationOffset)
    }

    /// Symbol attribution is the symbol index's answer for the offset the ABI
    /// layer reports, nothing more. The first vtable entry of ClassTest
    /// resolves to a real symbol through both readers.
    @Test func implementationSymbolsAttributeTheReportedOffset() throws {
        let methods = try firstMethods()
        let fileOffset = try #require(methods.file.implementationOffset)
        let expectedFileNames = machOFile.symbols(offset: fileOffset)?.map(\.name)
        #expect(expectedFileNames?.isEmpty == false)
        #expect(methods.file.implementationSymbols(in: machOFile)?.map(\.name) == expectedFileNames)

        // The image leg on its own evidence, so a `nil == nil` from an image
        // index that returned nothing cannot pass silently.
        let imageOffset = try #require(methods.image.implementationOffset)
        let expectedImageNames = machOImage.symbols(offset: imageOffset)?.map(\.name)
        #expect(expectedImageNames?.isEmpty == false)
        #expect(methods.image.implementationSymbols(in: machOImage)?.map(\.name) == expectedImageNames)
    }

    /// A method descriptor's implementation pointer for an `async` method
    /// lands on the async function pointer record, not on the machine code:
    /// IRGen substitutes the record's address wherever a normal function's
    /// would go (`GenMeta.cpp`, the `impl->isAsync()` branch).
    @Test func anAsyncMethodsImplementationIsItsAsyncFunctionPointerRecord() throws {
        let vtableClass = try Class(descriptor: SemanticFixtureSubjects.classDescriptor(named: "VTableBaseTest", in: machOFile), in: fileContext)
        let record = try SemanticFixtureSubjects.AsyncFunctionPointers(in: machOFile).vtableMethod
        let descriptorsPointingAtTheRecord = vtableClass.methodDescriptors.filter { $0.implementationOffset == record.offset }
        #expect(
            descriptorsPointingAtTheRecord.count == 1,
            "exactly one vtable slot of VTableBaseTest should carry the async method's record address"
        )
        #expect(record.resolvedDirectOffset(from: \.function) != record.offset)
    }

    // MARK: - Method override descriptors

    /// An override always has an implementation, and the reading context
    /// reports it at the same location.
    @Test func anOverridesImplementationAddressIsItsImplementationOffset() throws {
        let fileClass = try Class(descriptor: SemanticFixtureSubjects.classDescriptor(named: "SubclassTest", in: machOFile), in: fileContext)
        let imageClass = try Class(descriptor: SemanticFixtureSubjects.classDescriptor(named: "SubclassTest", in: machOImage), in: imageContext)
        let fileOverride = try required(fileClass.methodOverrideDescriptors.first)
        let imageOverride = try required(imageClass.methodOverrideDescriptors.first)
        #expect(fileOverride.implementationOffset != nil)
        #expect(try fileOverride.implementationAddress(in: fileContext) == fileOverride.implementationOffset)
        #expect(try imageOverride.implementationAddress(in: imageContext) == imageOverride.implementationOffset)
        // The override names the class it overrides into and the method it
        // replaces.
        #expect(try fileOverride.classDescriptor(in: fileContext) != nil)
        #expect(try fileOverride.methodDescriptor(in: fileContext) != nil)
    }

    // MARK: - Resilient witnesses

    @Test func aResilientWitnessesImplementationAddressIsItsImplementationOffset() throws {
        let fileWitness = try required(SemanticFixtureSubjects.firstConformanceWithResilientWitnesses(in: machOFile).resilientWitnesses.first)
        let imageWitness = try required(SemanticFixtureSubjects.firstConformanceWithResilientWitnesses(in: machOImage).resilientWitnesses.first)
        #expect(try fileWitness.implementationAddress(in: fileContext) == fileWitness.implementationOffset)
        #expect(try imageWitness.implementationAddress(in: imageContext) == imageWitness.implementationOffset)
        #expect(try fileWitness.requirement(in: fileContext) != nil)
        // A display helper; the string differs between the file and the
        // loaded image, but neither may be empty.
        #expect(fileWitness.implementationAddressString(in: machOFile)?.isEmpty == false)
        #expect(imageWitness.implementationAddressString(in: machOImage)?.isEmpty == false)
    }

    // MARK: - Protocol requirements

    /// The first requirement of `ProtocolWitnessTableTest` has no default
    /// implementation.
    @Test func aRequirementWithoutADefaultHasNoDefaultImplementationAddress() throws {
        let fileProtocol = try MachOSwiftSection.`Protocol`(descriptor: SemanticFixtureSubjects.protocolDescriptor(named: "ProtocolWitnessTableTest", in: machOFile), in: fileContext)
        let imageProtocol = try MachOSwiftSection.`Protocol`(descriptor: SemanticFixtureSubjects.protocolDescriptor(named: "ProtocolWitnessTableTest", in: machOImage), in: imageContext)
        let fileRequirement = try required(fileProtocol.requirements.first)
        let imageRequirement = try required(imageProtocol.requirements.first)
        #expect(fileRequirement.defaultImplementationOffset == nil)
        #expect(try fileRequirement.defaultImplementationAddress(in: fileContext) == nil)
        #expect(try imageRequirement.defaultImplementationAddress(in: imageContext) == nil)
    }

    /// `BasicDefaultProtocol.withDefault()` has a default implementation.
    @Test func aDefaultedRequirementsDefaultImplementationAddressIsItsOffset() throws {
        let fileProtocol = try MachOSwiftSection.`Protocol`(descriptor: SemanticFixtureSubjects.protocolDescriptor(named: "BasicDefaultProtocol", in: machOFile), in: fileContext)
        let imageProtocol = try MachOSwiftSection.`Protocol`(descriptor: SemanticFixtureSubjects.protocolDescriptor(named: "BasicDefaultProtocol", in: machOImage), in: imageContext)
        let fileRequirement = try required(fileProtocol.requirements.first { $0.layout.defaultImplementation.isValid })
        let imageRequirement = try required(imageProtocol.requirements.first { $0.layout.defaultImplementation.isValid })
        let defaultImplementationOffset = try #require(fileRequirement.defaultImplementationOffset)
        // The offset is the resolved target, never the pointer field's own
        // position: an implementation that returned `offset(of:)` instead of
        // resolving through it would land exactly there.
        #expect(defaultImplementationOffset != fileRequirement.offset(of: \.defaultImplementation))
        #expect(try fileRequirement.defaultImplementationAddress(in: fileContext) == fileRequirement.defaultImplementationOffset)
        #expect(try imageRequirement.defaultImplementationAddress(in: imageContext) == imageRequirement.defaultImplementationOffset)
    }

    // MARK: - Resilient class pattern

    /// A resilient-superclass class's pattern is reached through its
    /// singleton metadata initialization record's union field, the same
    /// location a direct resolution of that field gives.
    @Test func aResilientClassPatternIsWhereTheSingletonInitializationPoints() throws {
        let descriptor = try SemanticFixtureSubjects.classDescriptor(named: "ResilientChild", in: machOFile)
        #expect(descriptor.hasResilientSuperclass, "the union field only holds a pattern for a resilient-superclass class")
        let initialization = try required(try Class(descriptor: descriptor, in: fileContext).singletonMetadataInitialization)
        let pattern = try SemanticFixtureSubjects.resilientClassMetadataPattern(in: machOFile)
        #expect(initialization.resolvedDirectOffset(from: \.incompleteMetadata) == pattern.offset)
        // A null relocation function is meaningful, not missing data: it
        // tells the runtime to call `swift_relocateClassMetadata` with this
        // pattern instead. Every pointer resolves to a target other than the
        // pattern itself.
        for keyPath in [
            \ResilientClassMetadataPattern.Layout.destroy,
            \ResilientClassMetadataPattern.Layout.instanceVariableDestroyer,
            \ResilientClassMetadataPattern.Layout.data,
            \ResilientClassMetadataPattern.Layout.metaclass,
        ] {
            #expect(pattern.resolvedDirectOffset(from: keyPath) != pattern.offset)
        }
    }
}
