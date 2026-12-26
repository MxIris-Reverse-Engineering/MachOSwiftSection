import Foundation
import Testing
import MachOKit
import MachOFoundation
import Demangling
@testable import MachOSwiftSection
@_spi(Internals) import SwiftInspection
@testable import SwiftLayout
import SwiftSectionFixtureSupport

/// The size of an `Optional` and the bytes of its `nil`, compared with what the
/// compiler makes of the same type: `MemoryLayout`, and a literal `nil` stored
/// over other bytes. That is the compiler's constant, a second source beside the
/// value witness `ExtraInhabitantVsRuntimeTests` reads.
@Suite(.serialized)
struct OptionalLayoutTests {
    @Test(arguments: ExtraInhabitantFixture.resolvedShapes + ExtraInhabitantFixture.shapesWithoutExtraInhabitants)
    func theStoredNoneIsTheCompilersLiteral(shape: ExtraInhabitantShape) throws {
        let calculator = try StaticLayoutCalculator(machO: ExtraInhabitantFixture.machOFile())
        let optionalLayout = try calculator.optionalLayout(forWrappedTypeNode: calculator.typeNode(of: shape))
        #expect(try optionalLayout.layout.size == ExtraInhabitantFixture.optionalSize(of: shape))
        #expect(try optionalLayout.storedNoneBytes == ExtraInhabitantFixture.literalNoneBytes(of: shape))
    }

    @Test(arguments: ExtraInhabitantFixture.shapesWithoutExtraInhabitants)
    func aTagByteFollowsATypeWithoutExtraInhabitants(shape: ExtraInhabitantShape) throws {
        let calculator = try StaticLayoutCalculator(machO: ExtraInhabitantFixture.machOFile())
        let optionalLayout = try calculator.optionalLayout(forWrappedTypeNode: calculator.typeNode(of: shape))
        #expect(optionalLayout.noneEncoding == .tagByte(offset: optionalLayout.wrappedLayout.size))
        #expect(optionalLayout.testedNonePattern?.valuesByOffset == [optionalLayout.wrappedLayout.size: 1])
    }

    @Test func onlyTheSecondWordOfAStringIsTested() throws {
        let calculator = try StaticLayoutCalculator(machO: ExtraInhabitantFixture.machOFile())
        let shape = try #require(ExtraInhabitantFixture.resolvedShapes.first { $0.fieldName == "string" })
        let optionalLayout = try calculator.optionalLayout(forWrappedTypeNode: calculator.typeNode(of: shape))
        #expect(optionalLayout.testedNonePattern?.bytes.map(\.offset) == Array(8 ..< 16))
        #expect(optionalLayout.storedNoneBytes == [UInt8](repeating: 0, count: 16))
    }

    @Test(arguments: ExtraInhabitantFixture.refusedShapes)
    func aRefusedTypeStillHasItsSize(shape: ExtraInhabitantShape) throws {
        let calculator = try StaticLayoutCalculator(machO: ExtraInhabitantFixture.machOFile())
        let optionalLayout = try calculator.optionalLayout(forWrappedTypeNode: calculator.typeNode(of: shape))
        #expect(try optionalLayout.layout.size == ExtraInhabitantFixture.optionalSize(of: shape))
        guard case .unresolved = optionalLayout.noneEncoding else {
            Issue.record("\(optionalLayout.noneEncoding)")
            return
        }
        #expect(optionalLayout.testedNonePattern == nil)
        #expect(optionalLayout.storedNoneBytes == nil)
    }

    // MARK: - By mangled name

    @Test(arguments: ExtraInhabitantFixture.allShapes)
    func anOptionalFieldsTypeNameAnswersLikeItsWrappedType(shape: ExtraInhabitantShape) throws {
        let calculator = try StaticLayoutCalculator(machO: ExtraInhabitantFixture.machOFile())
        let fieldTypeName = try calculator.fieldTypeName("optional_\(shape.fieldName)", of: calculator.descriptor(named: "Shapes"))
        #expect(try calculator.optionalLayout(forMangledTypeName: fieldTypeName) == calculator.optionalLayout(forWrappedTypeNode: calculator.typeNode(of: shape)))
    }

    @Test func aTypeNameThatIsNoOptionalHasNoOptionalLayout() throws {
        let calculator = try StaticLayoutCalculator(machO: ExtraInhabitantFixture.machOFile())
        let fieldTypeName = try calculator.fieldTypeName("string", of: calculator.descriptor(named: "Shapes"))
        #expect(try calculator.optionalLayout(forMangledTypeName: fieldTypeName) == nil)
    }

    // MARK: - Generic parameters

    @Test func aClassBoundParameterIsOneReferenceInItsContext() throws {
        let calculator = try StaticLayoutCalculator(machO: ExtraInhabitantFixture.machOFile())
        let contextDescriptor = try calculator.descriptor(named: "ClassBoundContent")
        let fieldTypeName = try calculator.fieldTypeName("element", of: contextDescriptor)
        let optionalLayout = try #require(try calculator.optionalLayout(forMangledTypeName: fieldTypeName, inContextOfDescriptor: contextDescriptor))
        #expect(optionalLayout.storedNoneBytes == [UInt8](repeating: 0, count: 8))
        #expect(throws: ExtraInhabitantError.layoutUnknown(.genericParameterUnsubstituted)) {
            try calculator.optionalLayout(forMangledTypeName: fieldTypeName)
        }
    }

    @Test(arguments: [("boolean", [2]), ("integer", [0, 0, 0, 0, 0, 0, 0, 0, 1]), ("optionalBoolean", [3])] as [(String, [UInt8])])
    func aBoundParameterIsLaidOutAsItsArgument(argumentFieldName: String, storedNoneBytes: [UInt8]) throws {
        let calculator = try StaticLayoutCalculator(machO: ExtraInhabitantFixture.machOFile())
        let contextDescriptor = try calculator.descriptor(named: "Content")
        let argument = try calculator.typeNode(of: #require(ExtraInhabitantFixture.allShapes.first { $0.fieldName == argumentFieldName }))
        let optionalLayout = try calculator.optionalLayout(
            forMangledTypeName: calculator.fieldTypeName("element", of: contextDescriptor),
            inContextOfDescriptor: contextDescriptor,
            genericArgumentBinding: GenericArgumentBinding(argumentsByDepth: [[argument]])
        )
        #expect(optionalLayout?.storedNoneBytes == storedNoneBytes)
    }

    /// The argument of a parameter is stored as a pointer, where a field spelled
    /// `Int.Type?` is one byte.
    @Test func aMetatypeBoundToAParameterIsAPointer() throws {
        let calculator = try StaticLayoutCalculator(machO: ExtraInhabitantFixture.machOFile())
        let contextDescriptor = try calculator.descriptor(named: "Content")
        let metatypeHolder = try calculator.descriptor(named: "MetatypeHolder")
        let argument = try SymbolicDemangler.demangleType(for: calculator.fieldTypeName("thin", of: metatypeHolder), in: calculator.imageUniverse.rootImage.machO.context)
        let optionalLayout = try calculator.optionalLayout(
            forMangledTypeName: calculator.fieldTypeName("element", of: contextDescriptor),
            inContextOfDescriptor: contextDescriptor,
            genericArgumentBinding: GenericArgumentBinding(argumentsByDepth: [[argument]])
        )
        #expect(optionalLayout?.storedNoneBytes == [UInt8](repeating: 0, count: 8))
        #expect(try calculator.optionalLayout(forMangledTypeName: calculator.fieldTypeName("optional", of: metatypeHolder))?.storedNoneBytes == [1])
    }

    /// A `@_rawLayout` type compiled before Swift 6.4 left no trace of its
    /// storage: it reads as an empty struct, and a tag byte would be placed at 0.
    @Test func aNoncopyableGenericStructWithoutFieldsIsUnresolved() throws {
        let calculator = try StaticLayoutCalculator(machO: ExtraInhabitantFixture.machOFile())
        let typeNode = try SymbolicDemangler.demangleContext(for: calculator.descriptor(named: "EmptyToken").asContextDescriptorWrapper, in: calculator.imageUniverse.rootImage.machO.context)
        #expect(try calculator.optionalLayout(forWrappedTypeNode: typeNode).noneEncoding == .unresolved(.unrecordedStorage(qualifiedTypeName: "ExtraInhabitantFixture.EmptyToken")))
    }

    /// However deep the storage nobody recorded lies, everything behind it is at
    /// an offset nobody knows.
    @Test(arguments: [
        ("an Optional", "22ExtraInhabitantFixture10EmptyTokenVySiGSg"),
        ("an array", "s11InlineArrayVy$3_22ExtraInhabitantFixture10EmptyTokenVySiGG"),
        ("a struct with a reference after it", "22ExtraInhabitantFixture8WrappingVyAA10EmptyTokenVySiGG"),
        ("an Optional of that struct", "22ExtraInhabitantFixture8WrappingVyAA10EmptyTokenVySiGGSg"),
    ])
    func storageWithoutARecordIsFoundInside(container: String, mangledTypeName: String) throws {
        let calculator = try StaticLayoutCalculator(machO: ExtraInhabitantFixture.machOFile())
        let optionalLayout = try calculator.optionalLayout(forWrappedTypeNode: demangleAsNode(mangledTypeName, isType: true))
        #expect(optionalLayout.noneEncoding == .unresolved(.unrecordedStorage(qualifiedTypeName: "ExtraInhabitantFixture.EmptyToken")))
    }

    /// Compiled without reflection metadata a descriptor names no field record at
    /// all. Whatever the layout engine makes of that, no byte may be named.
    @Test(arguments: ["Plain", "Sole", "Crowded", "Boxed"])
    func aTypeWithoutAFieldDescriptorIsNeverAnswered(typeName: String) throws {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "UnreflectedTypesFixture",
            language: .swift,
            source: """
            import Foundation
            public struct Plain { public var number: Int; public var text: String }
            @objc public enum Sole: Int { case only }
            public enum Crowded { case \((0 ..< 256).map { "case\($0)" }.joined(separator: ", ")) }
            public enum Boxed { case text(String), none }
            """,
            arguments: ["-swift-version", "5", "-disable-reflection-metadata", "-target", "arm64-apple-macosx15.0"]
        )
        let calculator = try StaticLayoutCalculator(machO: MachOFile(url: library))
        let typeNode = try SymbolicDemangler.demangleContext(for: calculator.descriptor(named: typeName).asContextDescriptorWrapper, in: calculator.imageUniverse.rootImage.machO.context)
        let optionalLayout = try? calculator.optionalLayout(forWrappedTypeNode: typeNode)
        #expect(optionalLayout?.testedNonePattern == nil)
        #expect(throws: ExtraInhabitantError.self) { try calculator.extraInhabitantPattern(at: 0, ofTypeNode: typeNode) }
    }

    /// The fields behind one whose argument is a metatype move by the pointer it
    /// is stored as.
    @Test func aClassStoresAMetatypeArgumentAsAPointer() throws {
        let machOImage = try ExtraInhabitantFixture.machOImage()
        let calculator = try StaticLayoutCalculator(machO: machOImage)
        let ownerClass: AnyClass = try #require(NSClassFromString("ExtraInhabitantFixture.MetatypeOwner"))
        let runtimeOffsets = try ["box", "flag"].map { try ivar_getOffset(#require(class_getInstanceVariable(ownerClass, $0))) }
        #expect(try calculator.fieldLayout(of: calculator.descriptor(named: "MetatypeOwner")).computedFieldOffsets == runtimeOffsets)
    }

    // MARK: - Another architecture

    /// The layout engine counts a word as eight bytes.
    @Test func aThirtyTwoBitImageIsRefused() throws {
        let library = try CompiledFixtureCopies.patchedCopy(of: #require(ExtraInhabitantFixture.machOFile().url)) { bytes, _ in
            CompiledFixtureCopies.write(UInt32(0x0200_000C), at: 4, in: &bytes) // CPU_TYPE_ARM64_32
        }
        let calculator = try StaticLayoutCalculator(machO: MachOFile(url: library))
        let integer = try demangleAsNode("Si", isType: true)
        #expect(try calculator.optionalLayout(forWrappedTypeNode: integer).noneEncoding == .unresolved(.unsupportedArchitecture))
    }

    @Test func aTagByteIsKnownOnBoth64BitArchitectures() throws {
        let calculator = try StaticLayoutCalculator(machO: ExtraInhabitantFixture.x86MachOFile())
        let shapes = ExtraInhabitantFixture.allShapes
        let integer = try #require(shapes.first { $0.fieldName == "integer" })
        let reference = try #require(shapes.first { $0.fieldName == "reference" })
        #expect(try calculator.optionalLayout(forWrappedTypeNode: calculator.typeNode(of: integer)).noneEncoding == .tagByte(offset: 8))
        #expect(try calculator.optionalLayout(forWrappedTypeNode: calculator.typeNode(of: reference)).noneEncoding == .unresolved(.unsupportedArchitecture))
    }
}
