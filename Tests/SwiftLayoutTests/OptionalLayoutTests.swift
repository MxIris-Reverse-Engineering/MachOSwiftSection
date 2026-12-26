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
        #expect(throws: ExtraInhabitantError.unrecordedStorage(qualifiedTypeName: "ExtraInhabitantFixture.EmptyToken")) { try calculator.optionalLayout(forWrappedTypeNode: typeNode) }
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
        let typeNode = try demangleAsNode(mangledTypeName, isType: true)
        #expect(throws: ExtraInhabitantError.unrecordedStorage(qualifiedTypeName: "ExtraInhabitantFixture.EmptyToken")) { try calculator.optionalLayout(forWrappedTypeNode: typeNode) }
    }

    /// The same calculator, asked about another argument first.
    @Test func anAnswerForOneArgumentIsNotGivenForAnother() throws {
        let calculator = try StaticLayoutCalculator(machO: ExtraInhabitantFixture.machOFile())
        let overInteger = try calculator.optionalLayout(forWrappedTypeNode: demangleAsNode("22ExtraInhabitantFixture8OuterBoxV5InnerVySi_G", isType: true))
        #expect(overInteger.noneEncoding == .tagByte(offset: 8))
        let overToken = try demangleAsNode("22ExtraInhabitantFixture8OuterBoxV5InnerVyAA10EmptyTokenVySiG_G", isType: true)
        #expect(throws: ExtraInhabitantError.unrecordedStorage(qualifiedTypeName: "ExtraInhabitantFixture.EmptyToken")) { try calculator.optionalLayout(forWrappedTypeNode: overToken) }
    }

    /// For macOS 27 a noncopyable field's type is named in its record, where an
    /// earlier target hides it behind an accessor function.
    @Test(arguments: ["Holds", "AlignedHolds"])
    func aFieldWithoutARecordHidesTheOffsetOfTheNext(typeName: String) throws {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "NoncopyableFieldsFixture",
            language: .swift,
            source: """
            public final class Referent {}
            public struct Token<Element>: ~Copyable {}
            public struct Holds: ~Copyable { public let token: Token<Int>; public let object: Referent }
            @_alignment(16) public struct AlignedHolds: ~Copyable { public let token: Token<Int>; public let object: Referent }
            """,
            arguments: ["-swift-version", "5", "-target", "arm64-apple-macosx27.0"]
        )
        let calculator = try StaticLayoutCalculator(machO: MachOFile(url: library))
        let typeNode = try SymbolicDemangler.demangleContext(for: calculator.descriptor(named: typeName).asContextDescriptorWrapper, in: calculator.imageUniverse.rootImage.machO.context)
        #expect(throws: ExtraInhabitantError.unrecordedStorage(qualifiedTypeName: "NoncopyableFieldsFixture.Token")) { try calculator.optionalLayout(forWrappedTypeNode: typeNode) }
    }

    @Test func anEmptyArrayStoresNoElement() throws {
        let calculator = try StaticLayoutCalculator(machO: ExtraInhabitantFixture.machOFile())
        let typeNode = try demangleAsNode("s11InlineArrayVy$_22ExtraInhabitantFixture10EmptyTokenVySiGG", isType: true)
        #expect(try calculator.optionalLayout(forWrappedTypeNode: typeNode).noneEncoding == .tagByte(offset: 0))
    }

    /// Whether a borrow is the value or a pointer to it hangs on attributes of the
    /// referent no record carries.
    @Test func aBorrowIsRefused() throws {
        let calculator = try StaticLayoutCalculator(machO: ExtraInhabitantFixture.machOFile())
        let borrow = try demangleAsNode("SiBW", isType: true)
        #expect(throws: ExtraInhabitantError.unsupportedTypeKind(nodeKindName: "BuiltinBorrow")) { try calculator.optionalLayout(forWrappedTypeNode: borrow) }
    }

    /// Compiled without reflection metadata a descriptor names no field record at
    /// all, and a C type has no record of its layout either.
    @Test(arguments: [
        ("Plain", .unrecordedStorage(qualifiedTypeName: "UnreflectedTypesFixture.Plain")),
        ("Sole", .missingFieldDescriptor(qualifiedTypeName: "UnreflectedTypesFixture.Sole")),
        ("Crowded", .missingFieldDescriptor(qualifiedTypeName: "UnreflectedTypesFixture.Crowded")),
        ("Boxed", .missingFieldDescriptor(qualifiedTypeName: "UnreflectedTypesFixture.Boxed")),
        ("Lone", .importedType(qualifiedTypeName: "__C.Lone")),
    ] as [(String, ExtraInhabitantError)])
    func aTypeWithoutAFieldDescriptorIsNeverAnswered(typeName: String, reason: ExtraInhabitantError) throws {
        let header = FixtureCompiler.shared.productsDirectory.appendingPathComponent("UnreflectedTypesFixture-Bridging.h")
        try FileManager.default.createDirectory(at: header.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "typedef enum __attribute__((enum_extensibility(closed))) Lone : long { LoneOnly } Lone;\n".write(to: header, atomically: true, encoding: .utf8)
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "UnreflectedTypesFixture",
            language: .swift,
            source: """
            import Foundation
            public struct Plain { public var number: Int; public var text: String }
            @objc public enum Sole: Int { case only }
            public enum Crowded { case \((0 ..< 256).map { "case\($0)" }.joined(separator: ", ")) }
            public enum Boxed { case text(String), none }
            public func lone() -> Any.Type { Lone.self }
            """,
            arguments: ["-swift-version", "5", "-disable-reflection-metadata", "-target", "arm64-apple-macosx15.0", "-import-objc-header", header.path]
        )
        let calculator = try StaticLayoutCalculator(machO: MachOFile(url: library))
        let typeNode = try SymbolicDemangler.demangleContext(for: calculator.descriptor(named: typeName).asContextDescriptorWrapper, in: calculator.imageUniverse.rootImage.machO.context)
        #expect(throws: reason) { try calculator.optionalLayout(forWrappedTypeNode: typeNode) }
        #expect(throws: reason) { try calculator.extraInhabitantPattern(at: 0, ofTypeNode: typeNode) }
    }

    /// An enum with a layout of its own is still written as its payload is.
    @Test func aRecordOfTheEnumDoesNotVouchForItsPayload() throws {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "AlignedEnumFixture",
            language: .swift,
            source: """
            public final class Referent {}
            public struct Token<Element>: ~Copyable {}
            public struct Holds: ~Copyable { public let token: Token<Int>; public let object: Referent }
            @_alignment(16) public enum AlignedHolds: ~Copyable { case value(Holds), none }
            """,
            arguments: ["-swift-version", "5", "-target", "arm64-apple-macosx27.0"]
        )
        let calculator = try StaticLayoutCalculator(machO: MachOFile(url: library))
        let typeNode = try demangleAsNode("18AlignedEnumFixture12AlignedHoldsO", isType: true)
        #expect(throws: ExtraInhabitantError.unrecordedStorage(qualifiedTypeName: "AlignedEnumFixture.Token")) { try calculator.optionalLayout(forWrappedTypeNode: typeNode) }
    }

    /// Three function values, where any other function is one.
    @Test func aDifferentiableFunctionIsRefused() throws {
        let calculator = try StaticLayoutCalculator(machO: ExtraInhabitantFixture.machOFile())
        let typeNode = try demangleAsNode("S2fYjrc", isType: true)
        #expect(typeNode.print(using: .default) == "@differentiable(reverse) (Swift.Float) -> Swift.Float")
        #expect(throws: ExtraInhabitantError.layoutUnknown(.unsupportedTypeKind(nodeKindName: "DifferentiableFunctionType"))) {
            try calculator.optionalLayout(forWrappedTypeNode: typeNode)
        }
    }

    /// A malformed image, whose struct has a record of its layout and a field of
    /// its own type.
    @Test func aStructStoringItselfIsCyclic() throws {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "SelfStoringFixture",
            language: .swift,
            source: """
            public final class Referent {}
            public struct Twin { public var object: Referent }
            @_alignment(16) public struct Loop { public var other: Twin }
            public struct HoldsLoop { public var loop: Loop }
            """,
            arguments: ["-swift-version", "5", "-target", "arm64-apple-macosx15.0"]
        )
        let patched = try CompiledFixtureCopies.patchedCopy(of: library) { bytes, file in
            let calculator = try StaticLayoutCalculator(machO: file)
            func typeNamePosition(ofFirstFieldOf typeName: String) throws -> Int {
                try #require(calculator.descriptor(named: typeName).typeContextDescriptor.fieldDescriptor(in: file.context).records(in: file.context).first).offset + 4
            }
            let holderPosition = try typeNamePosition(ofFirstFieldOf: "HoldsLoop")
            let loopPosition = try typeNamePosition(ofFirstFieldOf: "Loop")
            let relativeOffset = bytes[holderPosition ..< holderPosition + 4].enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }
            CompiledFixtureCopies.write(Int32(holderPosition + Int(Int32(bitPattern: relativeOffset)) - loopPosition), at: loopPosition, in: &bytes)
        }
        let calculator = try StaticLayoutCalculator(machO: MachOFile(url: patched))
        let typeNode = try demangleAsNode("18SelfStoringFixture4LoopV", isType: true)
        #expect(throws: ExtraInhabitantError.layoutUnknown(.cyclicLayout)) { try calculator.optionalLayout(forWrappedTypeNode: typeNode) }
    }

    /// The fields behind one whose argument is a metatype move by the pointer it
    /// is stored as.
    @Test func aClassStoresAMetatypeArgumentAsAPointer() throws {
        let machOImage = try ExtraInhabitantFixture.machOImage()
        let calculator = try StaticLayoutCalculator(machO: machOImage)
        let ownerClass: AnyClass = try #require(NSClassFromString("ExtraInhabitantFixture.MetatypeOwner"))
        let runtimeOffsets = try ["box", "flag"].map { (name: String) in try ivar_getOffset(#require(class_getInstanceVariable(ownerClass, name))) }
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
        #expect(throws: ExtraInhabitantError.unsupportedArchitecture) { try calculator.optionalLayout(forWrappedTypeNode: integer) }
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
