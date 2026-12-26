import Foundation
import Testing
import MachOKit
import MachOFoundation
@testable import MachOSwiftSection
@testable import SwiftDeclarationRendering
import Demangling
@_spi(Internals) import SwiftInspection
import Semantic
import SwiftSectionFixtureSupport
import SwiftSectionTestingSupport

/// The field comments a loaded image prints, read from the metadata the
/// runtime builds.
@Suite(.serialized, ExclusiveImageAccess(FieldCommentProbe.moduleName))
struct RuntimeFieldCommentTests {
    /// Every field's comments, by `type.field`.
    private static func fieldComments(expandingOffsets: Bool = false, typeLayoutTransformer: TypeLayoutTransformer? = nil) async throws -> [String: String] {
        let machOImage = try FieldCommentProbe.loadedImage()
        var configuration = DeclarationRenderConfiguration.demangleOptions(.default)
        configuration.printFieldOffset = true
        configuration.printExpandedFieldOffsets = expandingOffsets
        configuration.printTypeLayout = true
        configuration.typeLayoutTransformer = typeLayoutTransformer
        var comments: [String: String] = [:]
        for descriptorWrapper in try machOImage.swift.typeContextDescriptors {
            let type: TypeContextWrapper
            switch descriptorWrapper {
            case .struct(let descriptor) where !descriptor.isGeneric: type = try .struct(Struct(descriptor: descriptor, in: machOImage.context))
            case .class(let descriptor) where !descriptor.isGeneric: type = try .class(Class(descriptor: descriptor, in: machOImage.context))
            default: continue
            }
            let typeName = try descriptorWrapper.typeContextDescriptor.name(in: machOImage.context)
            let renderer = FieldLayoutRenderer(type: type, metadata: nil, machO: machOImage, configuration: configuration)
            let fieldOffsets = renderer.fieldOffsets
            for (fieldIndex, record) in try descriptorWrapper.typeContextDescriptor.fieldDescriptor(in: machOImage.context).records(in: machOImage.context).enumerated() {
                let rendered = try await renderer.storedFieldComments(forFieldAtIndex: fieldIndex, mangledTypeName: record.mangledTypeName(in: machOImage.context), fieldOffsets: fieldOffsets)
                comments["\(typeName).\(try record.fieldName(in: machOImage.context))"] = rendered.string
            }
        }
        return comments
    }

    /// `Shelf.locked` holds a `Locked<Int>`, whose own field the compiler
    /// refers to through an accessor thunk — the deployment target's runtime
    /// cannot resolve a noncopyable generic's name — and that thunk reads
    /// `Value` from the arguments it is handed. Expanding `locked` asked the
    /// runtime for the field's type with none, and the thunk read a null
    /// vector. In a child process, which it ended.
    @Test func expandingAFieldBehindAnAccessorThunkDoesNotRunItWithoutArguments() async {
        await #expect(processExitsWith: .success) {
            let comments = try await Self.fieldComments(expandingOffsets: true)
            // The fixture must still have the shape: a thunk for the field.
            guard try FieldCommentProbe.hasAccessorThunkField(named: "guarded") else { exit(3) }
            exit(comments["Shelf.locked"]?.contains("guarded") == true ? EXIT_SUCCESS : 2)
        }
    }

    /// A type with no generic arguments has none for a thunk to read, and
    /// what the thunk names expands like any other field: `Shelf.locked`, met
    /// inside `Cupboard.shelf`, is one the compiler refers to by a thunk.
    @Test func expandingAFieldOfATypeWithoutParametersGoesThroughAnAccessorThunk() async throws {
        try #require(try FieldCommentProbe.hasAccessorThunkField(named: "locked"))
        let comment = try #require(try await Self.fieldComments(expandingOffsets: true)["Cupboard.shelf"])
        #expect(comment.contains("locked") && comment.contains("guarded"), "\(comment)")
    }

    /// The class's own members start behind a superclass whose length another
    /// module decides, and its descriptor counts from there: the field offset
    /// vector of `Child` is at 0. Taken for "no vector", the fields had no
    /// offsets.
    @Test func aFieldUnderAResilientSuperclassHasItsOffset() async throws {
        let comments = try await Self.fieldComments()
        let expectedOffset = try FieldCommentProbe.offsetOfChildField()
        #expect(comments["Child.own"]?.contains("Field offset: 0x\(String(expectedOffset, radix: 16, uppercase: true))") == true, "\(comments["Child.own"] ?? "no comments"), expected \(expectedOffset)")
    }

    /// A generic one keeps its arguments first, so the vector is at 1 — which
    /// is the superclass pointer in the metadata itself, printed as an offset.
    @Test func aFieldOfASpecializedClassUnderAResilientSuperclassHasItsOffset() throws {
        let metadata = try ClassMetadataObjCInterop.createInProcess(FieldCommentProbe.specializedGenericChild())
        let fieldOffsets = try metadata.fieldOffsets(in: .inProcess).map(Int.init)
        #expect(fieldOffsets == [try FieldCommentProbe.offsetOfGenericChildField()], "\(fieldOffsets)")
    }

    /// The runtime names the type of a `weak` or `unowned` field without the
    /// qualifier, and the comment showed the plain reference's layout.
    @Test(arguments: [
        ("Holder.weakReference", 0),
        ("Holder.unownedReference", 1),
        ("Holder.optionalUnownedReference", 0),
    ])
    func aQualifiedReferenceShowsItsStoragesLayout(fieldName: String, extraInhabitantCount: Int) async throws {
        let comment = try #require(try await Self.fieldComments()[fieldName])
        let typeLayoutLine = try #require(comment.components(separatedBy: "\n").first { $0.contains("Type Layout") }, "\(comment)")
        #expect(typeLayoutLine.contains("extraInhabitantCount: \(extraInhabitantCount))"), "\(typeLayoutLine)")
    }

    /// Whether the storage can be moved bitwise depends on who counts the
    /// referent: an object the Objective-C runtime may count cannot. A struct
    /// of the one field is laid out like it, so its metadata is the answer.
    @Test func anUnownedReferencesStorageIsMovedAsTheRuntimeMovesIt() async throws {
        let comments = try await Self.fieldComments(typeLayoutTransformer: TypeLayoutTransformer { typeLayout in
            SemanticString(components: AtomicComponent(string: "takable: \(typeLayout.flags.isBitwiseTakable), extra inhabitants: \(typeLayout.extraInhabitantCount)", type: .comment))
        })
        let machOImage = try FieldCommentProbe.loadedImage()
        var checkedHolderCount = 0
        for descriptor in try machOImage.swift.typeContextDescriptors {
            let typeName = try descriptor.typeContextDescriptor.name(in: machOImage.context)
            guard typeName.hasPrefix("Unowned") else { continue }
            let accessor = try #require(try descriptor.typeContextDescriptor.metadataAccessorFunction(in: machOImage.context))
            let typeLayout = try accessor(request: .init()).value.resolve(in: machOImage.context).valueWitnessTable(in: machOImage.context).typeLayout
            let comment = try #require(comments["\(typeName).reference"])
            #expect(comment.contains("takable: \(typeLayout.flags.isBitwiseTakable), extra inhabitants: \(typeLayout.extraInhabitantCount)"), "\(typeName): \(comment)")
            checkedHolderCount += 1
        }
        #expect(checkedHolderCount == 6)
    }

    /// A generic type's storage is chosen before its argument is known, so an
    /// `unowned` parameter is moved by the runtime whatever class it is bound
    /// to.
    @Test func anUnownedGenericParameterIsMovedLikeAnyObject() async throws {
        let machOImage = try FieldCommentProbe.loadedImage()
        let metadata = try StructMetadata.createInProcess(FieldCommentProbe.specializedGenericUnowned())
        var configuration = DeclarationRenderConfiguration.demangleOptions(.default)
        configuration.printTypeLayout = true
        configuration.typeLayoutTransformer = TypeLayoutTransformer { typeLayout in
            SemanticString(components: AtomicComponent(string: "takable: \(typeLayout.flags.isBitwiseTakable)", type: .comment))
        }
        let descriptorWrapper = try #require(try machOImage.swift.typeContextDescriptors.first { try $0.typeContextDescriptor.name(in: machOImage.context) == "GenericUnowned" })
        guard case .struct(let descriptor) = descriptorWrapper else { throw CocoaError(.featureUnsupported) }
        let renderer = FieldLayoutRenderer(type: try .struct(Struct(descriptor: descriptor, in: machOImage.context)), metadata: .struct(metadata), machO: machOImage, configuration: configuration)
        let record = try #require(try descriptor.fieldDescriptor(in: machOImage.context).records(in: machOImage.context).first)
        let comment = try await renderer.storedFieldComments(forFieldAtIndex: 0, mangledTypeName: record.mangledTypeName(in: machOImage.context), fieldOffsets: nil).string
        let isBitwiseTakable = try metadata.asMetadataWrapper(in: .inProcess).valueWitnessTable(in: .inProcess).typeLayout.flags.isBitwiseTakable
        #expect(comment.contains("takable: \(isBitwiseTakable)"), "\(comment)")
    }
}

/// A library whose classes inherit from another library's, built with library
/// evolution, and hold fields the runtime describes incompletely.
private enum FieldCommentProbe {
    static let moduleName = "FieldCommentProbe"
    private static let baseModuleName = "FieldCommentBase"

    private static let baseSource = """
    open class ResilientBase {
        public var first: Int = 1
        public var second: Int = 2
        public init() {}
    }
    """

    private static let source = """
    import FieldCommentBase
    import Foundation

    public struct Guarded<Value>: ~Copyable { public var value: Value }
    public struct Locked<Value>: ~Copyable { public var guarded: Guarded<Value> }
    public struct Shelf: ~Copyable { public var locked: Locked<Int> }
    public struct Cupboard: ~Copyable { public var shelf: Shelf }

    public final class Referent { public init() {} }

    public struct Holder {
        public weak var weakReference: Referent?
        public unowned var unownedReference: Referent
        public unowned var optionalUnownedReference: Referent?
    }

    public protocol Bound: AnyObject {}
    open class NativeBase { public init() {} }
    public struct UnownedNativeObject { public unowned var reference: Referent }
    public struct UnownedObjectiveCObject { public unowned var reference: NSObject }
    public struct UnownedAnyObject { public unowned var reference: AnyObject }
    public struct UnownedExistential { public unowned var reference: any Bound }
    public struct UnownedOptionalExistential { public unowned var reference: (any Bound)? }
    public struct UnownedNativeExistential { public unowned var reference: any NativeBase & Bound }
    public struct GenericUnowned<Element: AnyObject> { public unowned var reference: Element }

    @_cdecl("fieldCommentProbeSpecializedGenericUnowned")
    public func specializedGenericUnowned() -> UnsafeRawPointer { unsafeBitCast(GenericUnowned<Referent>.self as Any.Type, to: UnsafeRawPointer.self) }

    public class Child: ResilientBase { public var own: Int = 3 }
    public class GenericChild<Element>: ResilientBase { public var own: Int = 4 }

    @_cdecl("fieldCommentProbeOffsetOfChildField")
    public func offsetOfChildField() -> Int { offset(of: 3, in: Child()) }

    @_cdecl("fieldCommentProbeOffsetOfGenericChildField")
    public func offsetOfGenericChildField() -> Int { offset(of: 4, in: GenericChild<Int>()) }

    @_cdecl("fieldCommentProbeSpecializedGenericChild")
    public func specializedGenericChild() -> UnsafeRawPointer { unsafeBitCast(GenericChild<Int>.self as Any.Type, to: UnsafeRawPointer.self) }

    /// Where `value` lies in `object`, found by looking: no rule of the
    /// layout under test takes part.
    private func offset(of value: Int, in object: AnyObject) -> Int {
        withExtendedLifetime(object) {
            let start = Unmanaged.passUnretained(object).toOpaque()
            return (2 ..< 8).map { $0 * 8 }.first { start.load(fromByteOffset: $0, as: Int.self) == value } ?? -1
        }
    }
    """

    private static let libraryResult: Result<URL, any Swift.Error> = Result {
        // A runtime older than noncopyable generics, so that a field of one is
        // referred to through an accessor thunk.
        let target = ["-swift-version", "5", "-target", "arm64-apple-macos14.0"]
        let moduleDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("\(moduleName)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: moduleDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: moduleDirectory) }
        let base = try FixtureCompiler.shared.dynamicLibrary(
            named: baseModuleName,
            language: .swift,
            source: baseSource,
            arguments: target + ["-enable-library-evolution", "-emit-module", "-emit-module-path", moduleDirectory.appendingPathComponent("\(baseModuleName).swiftmodule").path]
        )
        let baseDirectory = base.deletingLastPathComponent().path
        return try FixtureCompiler.shared.dynamicLibrary(
            named: moduleName,
            language: .swift,
            source: source,
            arguments: target + ["-I", moduleDirectory.path, "-L", baseDirectory, "-l\(baseModuleName)", "-Xlinker", "-rpath", "-Xlinker", baseDirectory]
        )
    }

    static func libraryURL() throws -> URL { try libraryResult.get() }

    static func loadedImage() throws -> MachOImage {
        let libraryURL = try libraryURL()
        _ = libraryURL.path.withCString { dlopen($0, RTLD_NOW) }
        return try #require(MachOImage(name: libraryURL.deletingPathExtension().lastPathComponent), "the probe library did not load in-process: \(dlerror().map { String(cString: $0) } ?? "")")
    }

    static func hasAccessorThunkField(named fieldName: String) throws -> Bool {
        let machOImage = try loadedImage()
        for descriptor in try machOImage.swift.typeContextDescriptors {
            for record in try descriptor.typeContextDescriptor.fieldDescriptor(in: machOImage.context).records(in: machOImage.context) where try record.fieldName(in: machOImage.context) == fieldName {
                return try SymbolicDemangler.demangleType(for: record.mangledTypeName(in: machOImage.context), in: machOImage.context).contains(Node.Kind.accessorFunctionReference)
            }
        }
        return false
    }

    static func offsetOfChildField() throws -> Int { try call("fieldCommentProbeOffsetOfChildField", as: (@convention(c) () -> Int).self)() }

    static func offsetOfGenericChildField() throws -> Int { try call("fieldCommentProbeOffsetOfGenericChildField", as: (@convention(c) () -> Int).self)() }

    static func specializedGenericChild() throws -> Any.Type {
        unsafeBitCast(try call("fieldCommentProbeSpecializedGenericChild", as: (@convention(c) () -> UnsafeRawPointer).self)(), to: Any.Type.self)
    }

    static func specializedGenericUnowned() throws -> Any.Type {
        unsafeBitCast(try call("fieldCommentProbeSpecializedGenericUnowned", as: (@convention(c) () -> UnsafeRawPointer).self)(), to: Any.Type.self)
    }

    private static func call<Function>(_ name: String, as functionType: Function.Type) throws -> Function {
        _ = try loadedImage()
        let handle = try #require(try libraryURL().path.withCString { dlopen($0, RTLD_NOW) })
        return unsafeBitCast(try #require(dlsym(handle, name)), to: functionType)
    }
}
