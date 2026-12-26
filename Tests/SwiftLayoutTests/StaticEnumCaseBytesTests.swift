import Foundation
import Testing
import MachOKit
import MachOFoundation
import Demangling
@testable import MachOSwiftSection
@_spi(Internals) import SwiftInspection
@testable import SwiftLayout
@testable import SwiftSectionTestingSupport
import SwiftSectionFixtureSupport

/// The bytes a file's reader gives the empty cases of a single-payload enum are
/// the ones the enum's own value witnesses write in the loaded image.
@Suite(.serialized)
final class StaticEnumCaseBytesTests: MachOSwiftSectionFixtureTests, @unchecked Sendable {
    private func expectTheWitnessesBytes(inEveryEmptyCaseOf layoutResult: EnumLayoutCalculator.LayoutResult, metatype: Any.Type) throws {
        let patterns = try #require(RuntimeEnumCaseProjector.projectCasePatterns(
            enumMetadataPointer: unsafeBitCast(metatype, to: UnsafeRawPointer.self),
            payloadCaseCount: 1,
            caseCount: layoutResult.cases.count
        ))
        for (caseProjection, pattern) in zip(layoutResult.cases, patterns) where !caseProjection.isPayloadCase {
            #expect(caseProjection.patternResolution == .exactBytes, "case \(caseProjection.caseIndex)")
            #expect(caseProjection.memoryChanges == pattern.fixedBytes, "case \(caseProjection.caseIndex)")
        }
    }

    @Test(arguments: [("textOrState", "TextOrState"), ("tree", "Tree"), ("crowdedBoolean", "CrowdedBoolean")])
    func everyEmptyCaseHasTheWitnessesBytes(fieldName: String, typeName: String) throws {
        let calculator = try StaticLayoutCalculator(machO: ExtraInhabitantFixture.machOFile())
        let shape = try #require(ExtraInhabitantFixture.allShapes.first { $0.fieldName == fieldName })
        let layoutResult = try #require(calculator.enumCaseLayoutResult(forDescriptor: calculator.descriptor(named: typeName)))
        try expectTheWitnessesBytes(inEveryEmptyCaseOf: layoutResult, metatype: ExtraInhabitantFixture.metatype(of: shape))
    }

    @Test(arguments: ["SinglePayloadEnumTest", "SinglePayloadOverStructTest", "IndirectSinglePayloadEnumTest"])
    func theFixturesEnumsHaveTheWitnessesBytes(typeName: String) throws {
        let calculator = try StaticLayoutCalculator(machO: machOFile)
        let layoutResult = try #require(calculator.enumCaseLayoutResult(forDescriptor: calculator.descriptor(named: typeName)))
        let loadedDescriptor = try StaticLayoutCalculator(machO: machOImage).descriptor(named: typeName)
        let accessor = try #require(try loadedDescriptor.typeContextDescriptor.metadataAccessorFunction(in: imageContext))
        let metadataAddress = try UInt(bitPattern: machOImage.ptr) + UInt(accessor(request: .init()).value.resolve(in: imageContext).anyMetadata.offset)
        try expectTheWitnessesBytes(inEveryEmptyCaseOf: layoutResult, metatype: unsafeBitCast(metadataAddress, to: Any.Type.self))
    }

    /// A payload no rule covers leaves its cases as they were.
    @Test func aCaseOverAMultiPayloadEnumStaysUnresolved() throws {
        let calculator = try StaticLayoutCalculator(machO: ExtraInhabitantFixture.machOFile())
        let layoutResult = try #require(calculator.enumCaseLayoutResult(forDescriptor: calculator.descriptor(named: "ChoiceOrState")))
        #expect(layoutResult.cases.last?.patternResolution == .unresolvedExtraInhabitant(extraInhabitantIndex: 0))
    }

    /// The tag byte lies behind a payload whose size nobody recorded.
    @Test func aPayloadWithoutARecordIsNotProjected() throws {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "UnrecordedPayloadFixture",
            language: .swift,
            source: """
            public final class Referent {}
            public struct Token<Element>: ~Copyable {}
            public enum TokenOrNone: ~Copyable { case token(Token<Int>), none }
            """,
            arguments: ["-swift-version", "5", "-target", "arm64-apple-macosx27.0"]
        )
        let calculator = try StaticLayoutCalculator(machO: MachOFile(url: library))
        #expect(try calculator.enumCaseLayoutResult(forDescriptor: calculator.descriptor(named: "TokenOrNone")) == nil)
    }
}
