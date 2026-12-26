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
    private static func fieldComments(expandingOffsets: Bool = false) async throws -> [String: String] {
        let machOImage = try FieldCommentProbe.loadedImage()
        var configuration = DeclarationRenderConfiguration.demangleOptions(.default)
        configuration.printFieldOffset = true
        configuration.printExpandedFieldOffsets = expandingOffsets
        configuration.printTypeLayout = true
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

    public struct Guarded<Value>: ~Copyable { public var value: Value }
    public struct Locked<Value>: ~Copyable { public var guarded: Guarded<Value> }
    public struct Shelf: ~Copyable { public var locked: Locked<Int> }

    public final class Referent { public init() {} }

    public struct Holder {
        public weak var weakReference: Referent?
        public unowned var unownedReference: Referent
        public unowned var optionalUnownedReference: Referent?
    }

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

    private static func call<Function>(_ name: String, as functionType: Function.Type) throws -> Function {
        _ = try loadedImage()
        let handle = try #require(try libraryURL().path.withCString { dlopen($0, RTLD_NOW) })
        return unsafeBitCast(try #require(dlsym(handle, name)), to: functionType)
    }
}
