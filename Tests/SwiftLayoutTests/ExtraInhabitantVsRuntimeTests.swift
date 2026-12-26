import Foundation
import Testing
import MachOKit
import MachOFoundation
import Demangling
@testable import MachOSwiftSection
@_spi(Internals) import SwiftInspection
@testable import SwiftLayout
import SwiftSectionFixtureSupport

/// The bytes the static engine gives an extra inhabitant are the ones the type's
/// own value witness writes, no more and no fewer.
@Suite(.serialized)
struct ExtraInhabitantVsRuntimeTests {
    private func expectTheWitnessesBytes(of shape: ExtraInhabitantShape, with calculator: StaticLayoutCalculator<some MachOSwiftSectionRepresentableWithCache>) throws {
        let witness = try ExtraInhabitantWitness(of: ExtraInhabitantFixture.metatype(of: shape))
        let typeNode = try calculator.typeNode(of: shape)
        try #require(witness.count > 0)
        for index in Set([0, 1, 2, witness.count - 1]).sorted() where index < witness.count {
            let pattern = try calculator.extraInhabitantPattern(at: index, ofTypeNode: typeNode)
            #expect(pattern.valuesByOffset == witness.bytes(at: index), "extra inhabitant \(index)")
            #expect(pattern.bytes.allSatisfy { $0.bitMask == 0xFF })
        }
        #expect(throws: ExtraInhabitantError.indexOutOfRange(count: witness.count)) {
            try calculator.extraInhabitantPattern(at: witness.count, ofTypeNode: typeNode)
        }
    }

    @Test(arguments: ExtraInhabitantFixture.resolvedShapes)
    func aLoadedImagesTypesHaveTheWitnessesBytes(shape: ExtraInhabitantShape) throws {
        try expectTheWitnessesBytes(of: shape, with: StaticLayoutCalculator(machO: ExtraInhabitantFixture.machOImage()))
    }

    @Test(arguments: ExtraInhabitantFixture.resolvedShapes)
    func aFilesTypesHaveTheWitnessesBytes(shape: ExtraInhabitantShape) throws {
        try expectTheWitnessesBytes(of: shape, with: StaticLayoutCalculator(machO: ExtraInhabitantFixture.machOFile()))
    }

    /// Written out by hand, so that a fault shared by the engine and the helper
    /// reading the witness would show.
    @Test(arguments: [
        ("boolean", [0: 2]),
        ("threeCases", [0: 3]),
        ("manyCases", [0: 0x2C, 1: 0x01]),
        ("doublyOptionalBoolean", [0: 4]),
        ("booleanThenCases", [0: 2]),
        ("casesThenBoolean", [1: 2]),
        ("string", Dictionary(uniqueKeysWithValues: (8 ..< 16).map { ($0, 0) })),
        ("referenceThenString", Dictionary(uniqueKeysWithValues: (0 ..< 8).map { ($0, 0) })),
        ("stringThenReference", Dictionary(uniqueKeysWithValues: (8 ..< 16).map { ($0, 0) })),
        ("booleanThenString", Dictionary(uniqueKeysWithValues: (16 ..< 24).map { ($0, 0) })),
        ("any", Dictionary(uniqueKeysWithValues: (24 ..< 32).map { ($0, 0) })),
        ("tree", [0: 2, 1: 0, 2: 0, 3: 0, 4: 0, 5: 0, 6: 0, 7: 0]),
    ] as [(String, [Int: UInt8])])
    func theFirstExtraInhabitantIsTheKnownOne(fieldName: String, bytes: [Int: UInt8]) throws {
        let calculator = try StaticLayoutCalculator(machO: ExtraInhabitantFixture.machOFile())
        let shape = try #require(ExtraInhabitantFixture.resolvedShapes.first { $0.fieldName == fieldName })
        #expect(try calculator.extraInhabitantPattern(at: 0, ofTypeNode: calculator.typeNode(of: shape)).valuesByOffset == bytes)
    }

    @Test(arguments: ExtraInhabitantFixture.shapesWithoutExtraInhabitants)
    func aTypeWithoutExtraInhabitantsHasNoFirstOne(shape: ExtraInhabitantShape) throws {
        let calculator = try StaticLayoutCalculator(machO: ExtraInhabitantFixture.machOFile())
        #expect(try ExtraInhabitantWitness(of: ExtraInhabitantFixture.metatype(of: shape)).count == 0)
        #expect(throws: ExtraInhabitantError.indexOutOfRange(count: 0)) {
            try calculator.extraInhabitantPattern(at: 0, ofTypeNode: calculator.typeNode(of: shape))
        }
    }

    @Test(arguments: zip(ExtraInhabitantFixture.refusedShapes, [
        .multiPayloadEnum(qualifiedTypeName: "ExtraInhabitantFixture.Choice"),
        .multiPayloadEnum(qualifiedTypeName: "ExtraInhabitantFixture.Choice"),
        .unsupportedTypeKind(nodeKindName: "unmanaged(optional)"),
        .unsupportedTypeKind(nodeKindName: "unowned"),
        .unsupportedTypeKind(nodeKindName: "weak(optional)"),
        .importedType(qualifiedTypeName: "__C.ImportedFlag"),
    ] as [ExtraInhabitantError]))
    func aTypeNoRuleCoversIsRefusedWithItsReason(shape: ExtraInhabitantShape, reason: ExtraInhabitantError) throws {
        let calculator = try StaticLayoutCalculator(machO: ExtraInhabitantFixture.machOFile())
        #expect(try ExtraInhabitantWitness(of: ExtraInhabitantFixture.metatype(of: shape)).count > 0)
        #expect(throws: reason) {
            try calculator.extraInhabitantPattern(at: 0, ofTypeNode: calculator.typeNode(of: shape))
        }
    }

    /// Without reflection metadata an `@objc` enum, which has no extra inhabitant,
    /// looks like any other.
    @Test func anEnumWithoutAFieldDescriptorIsRefused() throws {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "UnreflectedEnumFixture",
            language: .swift,
            source: "public enum Unreflected { case first, second, third }",
            arguments: ["-swift-version", "5", "-disable-reflection-metadata", "-target", "arm64-apple-macosx15.0"]
        )
        let calculator = try StaticLayoutCalculator(machO: MachOFile(url: library))
        let typeNode = try SymbolicDemangler.demangleContext(for: calculator.descriptor(named: "Unreflected").asContextDescriptorWrapper, in: calculator.imageUniverse.rootImage.machO.context)
        #expect(throws: ExtraInhabitantError.missingFieldDescriptor(qualifiedTypeName: "UnreflectedEnumFixture.Unreflected")) {
            try calculator.extraInhabitantPattern(at: 0, ofTypeNode: typeNode)
        }
    }

    @Test func aGenericStructWithoutItsArgumentHasNoKnownLayout() throws {
        let calculator = try StaticLayoutCalculator(machO: ExtraInhabitantFixture.machOFile())
        let typeNode = try SymbolicDemangler.demangleContext(for: calculator.descriptor(named: "Pair").asContextDescriptorWrapper, in: calculator.imageUniverse.rootImage.machO.context)
        #expect(throws: ExtraInhabitantError.layoutUnknown(.genericParameterUnsubstituted)) {
            try calculator.extraInhabitantPattern(at: 0, ofTypeNode: typeNode)
        }
    }

    /// The compiler's constant and its value witness disagree on what an optional
    /// `unowned(unsafe)` reference leaves, which is why it is refused. Once they
    /// agree, a rule can be written.
    @Test func theCompilerDisagreesWithItselfOnAnOptionalUnmanagedReference() throws {
        let shape = try #require(ExtraInhabitantFixture.refusedShapes.first { $0.fieldName == "optionalUnmanagedReference" })
        let witnessed = try ExtraInhabitantWitness(of: ExtraInhabitantFixture.metatype(of: shape)).bytes(at: 0)
        #expect(witnessed[0] == 0)
        #expect(try ExtraInhabitantFixture.literalNoneBytes(of: shape).first == 1)
    }

    @Test func aNegativeIndexIsOutOfRange() throws {
        let calculator = try StaticLayoutCalculator(machO: ExtraInhabitantFixture.machOFile())
        #expect(throws: ExtraInhabitantError.indexOutOfRange(count: 254)) {
            try calculator.extraInhabitantPattern(at: -1, ofTypeNode: calculator.typeNode(of: ExtraInhabitantFixture.resolvedShapes[0]))
        }
    }

    /// On x86_64 Objective-C keeps a pointer's lowest bit, and the numbers step by
    /// two.
    @Test func anotherArchitectureIsRefused() throws {
        let calculator = try StaticLayoutCalculator(machO: ExtraInhabitantFixture.x86MachOFile())
        #expect(throws: ExtraInhabitantError.unsupportedArchitecture) {
            try calculator.extraInhabitantPattern(at: 0, ofTypeNode: calculator.typeNode(of: ExtraInhabitantFixture.resolvedShapes[1]))
        }
    }
}
