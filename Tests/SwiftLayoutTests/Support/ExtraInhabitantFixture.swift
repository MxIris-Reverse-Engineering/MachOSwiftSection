import Foundation
import Testing
import MachOKit
import MachOFoundation
import Demangling
@testable import MachOSwiftSection
@_spi(Internals) import SwiftInspection
@testable import SwiftLayout
import SwiftSectionFixtureSupport

/// A type of the fixture below: a stored field of its `Shapes` struct, whose
/// record names the type to the static engine, and an entry of the tables that
/// hand out the type's metadata and the bytes of a literal `nil`.
struct ExtraInhabitantShape: Sendable, CustomTestStringConvertible {
    let fieldName: String
    let typeSpelling: String

    var testDescription: String { "\(fieldName): \(typeSpelling)" }

    init(_ fieldName: String, _ typeSpelling: String) {
        self.fieldName = fieldName
        self.typeSpelling = typeSpelling
    }
}

/// A library holding one field of every shape, compiled while the tests run and
/// loaded into this process, so that the static answers can be compared with
/// what the compiler and the runtime do with the same types.
enum ExtraInhabitantFixture {
    private static let moduleName = "ExtraInhabitantFixture"

    /// Types whose extra inhabitants the static engine names.
    static let resolvedShapes: [ExtraInhabitantShape] = [
        .init("boolean", "Bool"),
        .init("reference", "Referent"),
        .init("closure", "() -> Void"),
        .init("cFunction", "@convention(c) () -> Void"),
        .init("block", "@convention(block) () -> Void"),
        .init("rawPointer", "UnsafeRawPointer"),
        .init("typedPointer", "UnsafeMutablePointer<Int>"),
        .init("opaquePointer", "OpaquePointer"),
        .init("unmanaged", "Unmanaged<Referent>"),
        .init("string", "String"),
        .init("character", "Character"),
        .init("array", "[Int]"),
        .init("dictionary", "[String: Int]"),
        .init("set", "Set<Int>"),
        .init("threeCases", "ThreeCases"),
        .init("manyCases", "ManyCases"),
        .init("referenceThenString", "ReferenceThenString"),
        .init("stringThenReference", "StringThenReference"),
        .init("booleanThenString", "BooleanThenString"),
        .init("booleanThenCases", "BooleanThenCases"),
        .init("casesThenBoolean", "CasesThenBoolean"),
        .init("pointerThenBoolean", "PointerThenBoolean"),
        .init("booleanThenChoice", "BooleanThenChoice"),
        .init("nestedStructs", "NestedStructs"),
        .init("genericBoolean", "Pair<Bool>"),
        .init("genericString", "Pair<String>"),
        .init("textOrState", "TextOrState"),
        .init("tree", "Tree"),
        .init("soleCase", "SoleCase"),
        .init("optionalBoolean", "Bool?"),
        .init("doublyOptionalBoolean", "Bool??"),
        .init("optionalReference", "Referent?"),
        .init("optionalString", "String?"),
        .init("any", "Any"),
        .init("error", "any Error"),
        .init("anyObject", "AnyObject"),
        .init("opaqueProtocol", "any OpaqueProtocol"),
        .init("classProtocol", "any ClassProtocol"),
        .init("twoClassProtocols", "any ClassProtocol & OpaqueProtocol & OtherProtocol"),
        .init("protocolMetatype", "any OpaqueProtocol.Type"),
        .init("anyMetatype", "Any.Type"),
        .init("classMetatype", "Referent.Type"),
        .init("constrainedProtocol", "any PrimaryProtocol<Int>"),
        .init("unownedReference", "HoldsUnowned"),
        .init("unmanagedReference", "HoldsUnmanaged"),
        .init("tuple", "(Bool, Referent)"),
        .init("integerThenBooleanTuple", "(Int, Bool)"),
        .init("inlineArray", "InlineArray<3, Bool>"),
        .init("coreFoundationReference", "CGColor"),
        // A metatype standing for a generic parameter is a pointer, though the
        // same metatype spelled as a field takes no storage.
        .init("pairOfMetatype", "Pair<Int.Type>"),
        .init("boxOfMetatype", "Box<Int.Type>"),
        .init("pairOfOptionalMetatype", "Pair<Int.Type?>"),
        .init("inlineArrayOfMetatype", "InlineArray<2, Int.Type>"),
        .init("metatypeHolder", "MetatypeHolder"),
        .init("metatypeInPack", "Packed<Int.Type, Bool>"),
        .init("metatypeFromAssociatedType", "HoldsAssociated<MetatypeSource>"),
    ]

    /// Types without an extra inhabitant: an `Optional` of them takes a tag byte.
    static let shapesWithoutExtraInhabitants: [ExtraInhabitantShape] = [
        .init("integer", "Int"),
        .init("void", "Void"),
        .init("numbers", "Numbers"),
        .init("rawEnum", "RawEnum"),
        .init("optionalInteger", "Int?"),
        .init("crowdedBoolean", "CrowdedBoolean"),
        .init("weakReference", "HoldsWeak"),
        .init("optionalUnownedReference", "HoldsOptionalUnowned"),
        .init("rectangle", "CGRect"),
    ]

    /// Types the static engine must refuse although they have some.
    static let refusedShapes: [ExtraInhabitantShape] = [
        .init("choice", "Choice"),
        .init("choiceThenInteger", "ChoiceThenInteger"),
        .init("optionalUnmanagedReference", "HoldsOptionalUnmanaged"),
        .init("unownedProtocol", "HoldsUnownedProtocol"),
        .init("weakProtocol", "HoldsWeakProtocol"),
        .init("imported", "ImportedFlag"),
    ]

    static let allShapes = resolvedShapes + shapesWithoutExtraInhabitants + refusedShapes

    private static let source = """
    import CoreGraphics
    import Foundation

    public final class Referent { public init() {} }
    public protocol OpaqueProtocol {}
    public protocol OtherProtocol {}
    public protocol ClassProtocol: AnyObject {}
    public protocol PrimaryProtocol<Element> { associatedtype Element }
    public enum ThreeCases { case first, second, third }
    public enum ManyCases { case \((0 ..< 300).map { "case\($0)" }.joined(separator: ", ")) }
    @objc public enum RawEnum: Int { case first, second }
    public enum Choice { case left(Referent), right(Referent), neither }
    public enum TextOrState { case text(String), loading, failed }
    public enum ChoiceOrState { case choice(Choice), loading }
    public indirect enum Tree { case node(Tree), leaf, sentinel }
    public enum SoleCase { case only(String) }
    /// More empty cases than `Bool` has extra inhabitants: the rest takes a tag byte.
    public enum CrowdedBoolean { case value(Bool), \((0 ..< 300).map { "case\($0)" }.joined(separator: ", ")) }
    public struct ReferenceThenString { public var reference: Referent; public var text: String }
    public struct StringThenReference { public var text: String; public var reference: Referent }
    public struct BooleanThenString { public var flag: Bool; public var text: String }
    public struct BooleanThenCases { public var flag: Bool; public var cases: ThreeCases }
    public struct CasesThenBoolean { public var cases: ThreeCases; public var flag: Bool }
    public struct PointerThenBoolean { public var pointer: UnsafeRawPointer; public var flag: Bool }
    public struct BooleanThenChoice { public var flag: Bool; public var choice: Choice }
    public struct ChoiceThenInteger { public var choice: Choice; public var number: Int }
    public struct NestedStructs { public var number: Int; public var inner: BooleanThenString; public var flag: Bool }
    public struct Numbers { public var first: Int32; public var second: Int8 }
    public struct Pair<Element> { public var number: Int; public var element: Element }
    public struct HoldsUnowned { public unowned var reference: Referent }
    public struct HoldsOptionalUnowned { public unowned var reference: Referent? }
    public struct HoldsUnmanaged { public unowned(unsafe) var reference: Referent }
    public struct HoldsOptionalUnmanaged { public unowned(unsafe) var reference: Referent? }
    public struct HoldsWeak { public weak var reference: Referent? }
    public struct HoldsUnownedProtocol { public unowned var reference: any ClassProtocol }
    public struct HoldsWeakProtocol { public weak var reference: (any ClassProtocol)? }
    public struct Box<Element> { public var element: Element; public var text: String }
    public struct MetatypeHolder { public var thin: Int.Type; public var optional: Int.Type?; public var text: String }
    public struct Packed<each Element> { public var elements: (repeat each Element) }
    public protocol Source { associatedtype Value }
    public enum MetatypeSource: Source { public typealias Value = Int.Type }
    public struct HoldsAssociated<Origin: Source> { public var flag: Bool; public var value: Origin.Value }
    /// Its last field moves with the size of the one before.
    public final class MetatypeOwner { public var box: Box<Int.Type>; public var flag = true; init(box: Box<Int.Type>) { self.box = box } }
    /// No field record, like a `@_rawLayout` type compiled before Swift 6.4.
    public struct EmptyToken<Element>: ~Copyable {}
    public struct Wrapping<Content: ~Copyable>: ~Copyable { public let content: Content; public let object: Referent }
    /// What `Inner` stores depends on an argument its own name does not carry.
    public struct OuterBox<Content: ~Copyable>: ~Copyable { public struct Inner: ~Copyable { public let content: Content } }

    /// Fields that only mean something in the context of the type declaring them.
    public struct ClassBoundContent<Element: AnyObject> { public var element: Element? }
    public struct Content<Element> { public var element: Element? }

    public struct Shapes {
    \(allShapes.map { "    public var \($0.fieldName): \($0.typeSpelling)" }.joined(separator: "\n"))
    \(allShapes.map { "    public var optional_\($0.fieldName): (\($0.typeSpelling))?" }.joined(separator: "\n"))
    }

    @_cdecl("extraInhabitantFixtureMetadata")
    public func metadata(_ index: Int) -> UnsafeRawPointer {
        let types: [Any.Type] = [
    \(allShapes.map { "        (\($0.typeSpelling)).self" }.joined(separator: ",\n"))
        ]
        return unsafeBitCast(types[index], to: UnsafeRawPointer.self)
    }

    @_cdecl("extraInhabitantFixtureOptionalSize")
    public func optionalSize(_ index: Int) -> Int {
        [
    \(allShapes.map { "        MemoryLayout<(\($0.typeSpelling))?>.size" }.joined(separator: ",\n"))
        ][index]
    }

    /// Stores a literal `nil`: the compiler's constant, not a value witness.
    @_cdecl("extraInhabitantFixtureStoreNone")
    public func storeNone(_ index: Int, _ destination: UnsafeMutableRawPointer) {
        switch index {
    \(allShapes.enumerated().map { "    case \($0.offset): destination.assumingMemoryBound(to: ((\($0.element.typeSpelling))?).self).initialize(to: nil)" }.joined(separator: "\n"))
        default: fatalError()
        }
    }
    """

    private struct Library: @unchecked Sendable {
        let url: URL
        let handle: UnsafeMutableRawPointer
    }

    /// A C struct has a layout record in the image using it and no other trace.
    private static func bridgingHeader() throws -> URL {
        let url = FixtureCompiler.shared.productsDirectory.appendingPathComponent("\(moduleName)-Bridging.h")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#include <stdbool.h>\ntypedef struct ImportedFlag { long number; bool flag; } ImportedFlag;\n".write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private static func compile(named name: String, target: String) throws -> URL {
        // `InlineArray` needs macOS 26. Optimized: `storeNone` is then the
        // constant a client's code holds.
        try FixtureCompiler.shared.dynamicLibrary(
            named: name,
            language: .swift,
            source: source,
            arguments: ["-swift-version", "5", "-O", "-target", target, "-import-objc-header", bridgingHeader().path]
        )
    }

    private static let library = Result {
        let url = try compile(named: moduleName, target: "arm64-apple-macosx26.0")
        return Library(url: url, handle: try #require(dlopen(url.path, RTLD_NOW), "cannot load \(url.path)"))
    }

    static func machOImage() throws -> MachOImage {
        try #require(MachOImage(name: library.get().url.deletingPathExtension().lastPathComponent))
    }

    static func machOFile() throws -> MachOFile {
        try MachOFile(url: library.get().url)
    }

    /// The same source for x86_64, which this process only reads.
    static func x86MachOFile() throws -> MachOFile {
        try MachOFile(url: compile(named: moduleName + "X86", target: "x86_64-apple-macosx26.0"))
    }

    private static func function<Function>(_ name: String, as type: Function.Type) throws -> Function {
        unsafeBitCast(try #require(dlsym(library.get().handle, name)), to: type)
    }

    private static func index(of shape: ExtraInhabitantShape) throws -> Int {
        try #require(allShapes.firstIndex { $0.fieldName == shape.fieldName })
    }

    static func metatype(of shape: ExtraInhabitantShape) throws -> Any.Type {
        let metadata = try function("extraInhabitantFixtureMetadata", as: (@convention(c) (Int) -> UnsafeRawPointer).self)
        return unsafeBitCast(metadata(try index(of: shape)), to: Any.Type.self)
    }

    static func optionalSize(of shape: ExtraInhabitantShape) throws -> Int {
        try function("extraInhabitantFixtureOptionalSize", as: (@convention(c) (Int) -> Int).self)(index(of: shape))
    }

    /// The bytes of an `Optional` of the shape after the literal `nil` was stored
    /// over bytes of `0xAA`.
    static func literalNoneBytes(of shape: ExtraInhabitantShape) throws -> [UInt8] {
        let storeNone = try function("extraInhabitantFixtureStoreNone", as: (@convention(c) (Int, UnsafeMutableRawPointer) -> Void).self)
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: try optionalSize(of: shape), alignment: 16)
        defer { buffer.deallocate() }
        buffer.initializeMemory(as: UInt8.self, repeating: 0xAA)
        storeNone(try index(of: shape), try #require(buffer.baseAddress))
        return Array(buffer)
    }
}

// MARK: - Asking the static engine

extension StaticLayoutCalculator {
    func descriptor(named name: String) throws -> TypeContextDescriptorWrapper {
        let context = imageUniverse.rootImage.machO.context
        return try #require(try imageUniverse.rootImage.machO.swift.typeContextDescriptors.first {
            try $0.namedContextDescriptor.name(in: context) == name
        }, "the fixture declares no \(name)")
    }

    /// The type name a field's record carries.
    func fieldTypeName(_ fieldName: String, of descriptor: TypeContextDescriptorWrapper) throws -> MangledName {
        let context = imageUniverse.rootImage.machO.context
        let record = try #require(try descriptor.typeContextDescriptor.fieldDescriptor(in: context).records(in: context).first {
            try $0.fieldName(in: context) == fieldName
        }, "no field \(fieldName)")
        return try record.mangledTypeName(in: context)
    }

    func typeNode(of shape: ExtraInhabitantShape) throws -> Node {
        try SymbolicDemangler.demangleType(for: fieldTypeName(shape.fieldName, of: descriptor(named: "Shapes")), in: imageUniverse.rootImage.machO.context)
    }
}

extension FixedBytePattern {
    /// The bytes by offset; every pattern the engine gives fixes whole bytes.
    var valuesByOffset: [Int: UInt8] {
        Dictionary(uniqueKeysWithValues: bytes.map { ($0.offset, $0.value) })
    }
}
