import Foundation
import Testing
import MachOKit
import MachOFoundation
import MachODependencies
@testable import MachOSwiftSection
@testable import SwiftDeclarationRendering
import Demangling
@_spi(Internals) import SwiftInspection
import SwiftSectionFixtureSupport
import SwiftSectionTestingSupport
import SwiftThunkAnalysis

/// A thunk whose answer holds another opaque type a thunk decides, read
/// in-process (evolution proposal `in-process-accessor-thunks-from-file`).
///
/// The inner opaque type is expanded in the file, out of sight of the rewrite
/// that reads the process, and everything that rewrite would have done with
/// it — telling its branches, taking the one asked for, reducing a member
/// once its parameter is bound — has to be done all the same.
@Suite(.serialized, ExclusiveImageAccess(NestedThunkProbe.moduleName))
struct NestedLoadedThunkTests {
    private struct Witness {
        let conformingType: String
        let loaded: Node.OpaqueTypeResolution
        let file: Node.OpaqueTypeResolution
        /// What the runtime gets by running the thunks; `nil` for a generic
        /// conformer.
        let runtimeAnswer: Node?
    }

    /// Every `Body` witness of the probe, resolved in-process — without the
    /// runtime, which would answer for a conformer that is not generic — and
    /// from the file.
    private func witnesses() throws -> [Witness] {
        let machOImage = try NestedThunkProbe.loadedImage()
        let machOFile = try NestedThunkProbe.machOFile()
        var witnesses: [Witness] = []
        for (loadedAssociatedType, fileAssociatedType) in try zip(machOImage.swift.associatedTypes, machOFile.swift.associatedTypes) {
            let conformingType = try SymbolicDemangler.demangleType(for: fileAssociatedType.conformingTypeName, in: machOFile.context).print(using: .default)
            for (loadedRecord, fileRecord) in zip(loadedAssociatedType.records, fileAssociatedType.records) where try fileRecord.name(in: machOFile.context) == "Body" {
                let loadedName = try loadedRecord.substitutedTypeName(in: machOImage.context)
                witnesses.append(try Witness(
                    conformingType: conformingType,
                    loaded: SymbolicDemangler.demangleType(for: loadedName, in: machOImage.context)
                        .resolveOpaqueTypeCollectingConditionalCandidates(in: machOImage),
                    file: SymbolicDemangler.demangleType(for: fileRecord.substitutedTypeName(in: machOFile.context), in: machOFile.context)
                        .resolveOpaqueTypeCollectingConditionalCandidates(in: machOFile),
                    runtimeAnswer: InProcessAccessorFunctionResolution.witnessNode(witnessMangledName: loadedName, conformingTypeName: loadedAssociatedType.conformingTypeName, in: machOImage)
                ))
            }
        }
        return witnesses
    }

    /// The witness of `typeName`, its thunks read by `resolver` or, without
    /// one, by the disassembling resolver told where the core library is.
    private func witness(of typeName: String, resolvedBy resolver: (any AccessorThunkResolving)? = nil) throws -> Witness {
        let resolver = try resolver ?? DisassemblingAccessorThunkResolver(searchPaths: NestedThunkProbe.searchPaths())
        return try AccessorThunkResolution.$taskResolver.withValue(resolver) {
            try #require(try witnesses().first { $0.conformingType.hasPrefix("\(NestedThunkProbe.moduleName).\(typeName)") })
        }
    }

    private static func branchTexts(_ resolution: Node.OpaqueTypeResolution) -> [String] {
        resolution.conditionalCandidates.map { candidate in
            let availability = candidate.availability.map { "\($0.isSatisfiedBranch ? "" : "before ")\($0.major).\($0.minor)" } ?? "always"
            return "\(availability): \(candidate.substitutedNode.print(using: .default))"
        }
    }

    @Test func theInnerThunksBranchesAreToldAsTheyAreOffline() throws {
        let outer = try witness(of: "Outer")
        #expect(outer.loaded.node.print(using: .default) == outer.file.node.print(using: .default))
        #expect(Self.branchTexts(outer.loaded) == Self.branchTexts(outer.file))
        // Two thunks of two branches each, or there was nothing nested.
        #expect(outer.loaded.conditionalCandidates.count == 4, "\(Self.branchTexts(outer.loaded))")
    }

    /// `Both` holds `inner(_:)` twice: once itself, read in the process, and
    /// once inside `Outer`'s thunk, read in the file. It is one thunk all the
    /// same. Told apart, it was listed twice, and asking for its other branch
    /// changed one of the two places, for a type no system has.
    @Test func aThunkMetByBothReadersIsOneThunk() throws {
        let both = try witness(of: "Both")
        #expect(Self.branchTexts(both.loaded) == Self.branchTexts(both.file))
        #expect(both.loaded.conditionalCandidates.count == 4, "\(Self.branchTexts(both.loaded))")
    }

    /// A branch is also told on its own, apart from the witness. `wrapped(_:)`
    /// is met in the file, inside `Deep`'s thunk, and its branch refers to
    /// `inner(_:)` by an offset there, which means nothing to whoever is told.
    @Test func aBranchToldOnItsOwnRefersToNoFile() throws {
        let deep = try witness(of: "Deep")
        #expect(deep.loaded.conditionalCandidates.count == 6, "\(Self.branchTexts(deep.loaded))")
        for resolution in [deep.loaded, deep.file] {
            for candidate in resolution.conditionalCandidates {
                #expect(!candidate.candidateTypeNode.holdsPositionInImage, "\(candidate.candidateTypeNode.print(using: .default))")
            }
        }
        #expect(deep.loaded.conditionalCandidates.map { $0.candidateTypeNode.print(using: .default) } == deep.file.conditionalCandidates.map { $0.candidateTypeNode.print(using: .default) })
    }

    /// The tree a file leaves may name an opaque type instead of pointing at
    /// it, and the image that asks may be the one declaring it: here the core
    /// library is asked about what the client's file says. The descriptor is
    /// found by an offset in the loaded image, and what it holds is read by
    /// address.
    @Test func anOpaqueTypeALoadedImageDeclaresIsExpandedByName() throws {
        let clientFile = try NestedThunkProbe.machOFile()
        let coreImage = try NestedThunkProbe.loadedCoreImage()
        let record = try #require(try clientFile.swift.associatedTypes
            .first { try SymbolicDemangler.demangleType(for: $0.conformingTypeName, in: clientFile.context).print(using: .default) == "\(NestedThunkProbe.moduleName).Named" }?
            .records.first { try $0.name(in: clientFile.context) == "Body" })
        let witnessNode = try SymbolicDemangler.demangleType(for: record.substitutedTypeName(in: clientFile.context), in: clientFile.context)
        // Told of no search path, the file's reader finds the core library
        // nowhere and leaves the name.
        let namingNode = AccessorThunkResolution.$taskResolver.withValue(DisassemblingAccessorThunkResolver(searchPaths: [])) {
            witnessNode.expandingNestedOpaqueTypes(in: clientFile, rewriteState: Node.OpaqueTypeRewriteState())
        }
        try #require(namingNode.contains(Node.Kind.opaqueReturnTypeOf), "\(namingNode.print(using: .default))")
        let loadedText = try namingNode.resolveOpaqueType(in: coreImage).print(using: .default)
        let fileText = try namingNode.resolveOpaqueType(in: NestedThunkProbe.coreMachOFile()).print(using: .default)
        #expect(loadedText == fileText)
        #expect(loadedText.hasPrefix("NestedThunkCore.MemberBox<"), "\(loadedText)")
    }

    /// `middle(_:)` and `plain(_:)`, which no thunk decides, both name
    /// `Content.Member`, and `Client` binds `Content` to `Leaf`, whose
    /// `Member` is `Int`. In the file they are expanded before `Content` is
    /// bound, so the members are there to reduce only afterwards — and
    /// nothing opaque is left by then to set off the rewrite that reduces
    /// them. Compared with the runtime: the offline reading leaves a member
    /// that an expansion's last substitution made concrete as it is.
    @Test func membersOfAParameterBoundLaterAreReduced() throws {
        let client = try witness(of: "Client")
        let runtimeAnswer = try #require(client.runtimeAnswer).print(using: .default)
        #expect(runtimeAnswer == "NestedThunkCore.Pair<NestedThunkCore.Circle<NestedThunkCore.Leaf>, NestedThunkCore.Pair<NestedThunkCore.MemberBox<Swift.Int>, NestedThunkCore.MemberBox<Swift.Int>>>")
        #expect(client.loaded.node.print(using: .default) == runtimeAnswer)
        #expect(client.loaded.conditionalCandidates.map(\.availability) == client.file.conditionalCandidates.map(\.availability))
    }

    /// The branch an older system takes may hold something no reader can
    /// name. Its comment then says so; the current system's type in its place
    /// would be a real type, and the wrong one.
    @Test func aBranchThatCannotBeToldIsNotReplacedByTheOther() throws {
        let outer = try witness(of: "Outer", resolvedBy: UnreadableBranchResolver(
            typeName: "Square",
            resolver: DisassemblingAccessorThunkResolver(searchPaths: NestedThunkProbe.searchPaths())
        ))
        let innerFallback = try #require(outer.loaded.conditionalCandidates.first { $0.availability?.minor == 1 && $0.availability?.isSatisfiedBranch == false })
        let text = innerFallback.substitutedNode.print(using: .default)
        #expect(text.contains("accessor function at"), "\(text)")
        #expect(text != outer.loaded.node.print(using: .default))
    }
}

/// The disassembling resolver, except that a branch naming `typeName` refers
/// to a thunk nobody can read instead.
private struct UnreadableBranchResolver: AccessorThunkResolving {
    let typeName: String
    let resolver: DisassemblingAccessorThunkResolver

    func underlyingTypes(forAccessorThunkAt offset: Int, in machO: MachOFile, ownerLayout: AccessorThunkOwnerLayout) -> [ConditionalUnderlyingType] {
        resolver.underlyingTypes(forAccessorThunkAt: offset, in: machO, ownerLayout: ownerLayout).map { underlyingType in
            guard underlyingType.typeNode.print(using: .default).contains(".\(typeName)<") else { return underlyingType }
            let referenceNode = Node.create(kind: .type, children: [Node.create(kind: .accessorFunctionReference, index: 12)])
            return ConditionalUnderlyingType(availability: underlyingType.availability, typeNode: referenceNode)
        }
    }
}

/// Opaque types SE-0360's `if #available` decides, one inside the other, in
/// a library built for a system older than both checks — and inside them two
/// no thunk decides, which a second library declares with library evolution:
/// a module's own the compiler sees through, and leaves no reference to. That
/// is how SwiftUI's thunks refer to SwiftUICore's opaque types.
///
/// `Content` conforms to two protocols: of a parameter with one, the compiler
/// names a member without its protocol, and then no reader finds the record
/// that says what the member is.
private enum NestedThunkProbe {
    static let moduleName = "NestedThunkProbe"
    static let coreModuleName = "NestedThunkCore"

    private static let coreSource = """
    public protocol Shape { associatedtype Member; associatedtype Body; var body: Body { get } }
    public protocol Tagged {}
    public struct Leaf: Shape, Tagged { public typealias Member = Int; public init() {}; public var body: Int { 0 } }
    public struct MemberBox<Value>: Shape { public typealias Member = Value; public init() {}; public var body: Int { 0 } }
    public struct Square<Content>: Shape { public typealias Member = Content; public init() {}; public var body: Int { 0 } }
    public struct Circle<Content>: Shape { public typealias Member = Content; public init() {}; public var body: Int { 0 } }
    public struct Pair<First, Second>: Shape {
        public typealias Member = First
        let first: First
        let second: Second
        public init(_ first: First, _ second: Second) { self.first = first; self.second = second }
        public var body: Int { 0 }
    }
    public func plain<Content: Shape & Tagged>(_ content: Content) -> some Shape { MemberBox<Content.Member>() }
    public func middle<Content: Shape & Tagged>(_ content: Content) -> some Shape { Pair(plain(content), MemberBox<Content.Member>()) }
    """

    private static let source = """
    import NestedThunkCore
    public func inner<Content: Shape & Tagged>(_ content: Content) -> some Shape {
        if #available(macOS 26.1, *) { return Circle<Content>() } else { return Square<Content>() }
    }
    public struct Outer<Content: Shape & Tagged>: Shape {
        public typealias Member = Content
        let content: Content
        public init(content: Content) { self.content = content }
        public var body: some Shape {
            if #available(macOS 26.0, *) { return Pair(inner(content), middle(content)) } else { return MemberBox<Content>() }
        }
    }
    public struct Both<Content: Shape & Tagged>: Shape {
        public typealias Member = Content
        let content: Content
        public init(content: Content) { self.content = content }
        public var body: some Shape { Pair(inner(content), Outer(content: content).body) }
    }
    public func wrapped<Content: Shape & Tagged>(_ content: Content) -> some Shape {
        if #available(macOS 26.2, *) { return Pair(inner(content), Circle<Content>()) } else { return MemberBox<Content>() }
    }
    public struct Deep<Content: Shape & Tagged>: Shape {
        public typealias Member = Content
        let content: Content
        public init(content: Content) { self.content = content }
        public var body: some Shape {
            if #available(macOS 26.0, *) { return Pair(wrapped(content), Circle<Content>()) } else { return MemberBox<Content>() }
        }
    }
    public struct Named: Shape {
        public typealias Member = Never
        public init() {}
        public var body: some Shape { plain(Leaf()) }
    }
    public struct Client: Shape {
        public typealias Member = Never
        public init() {}
        public var body: some Shape { Outer(content: Leaf()).body }
    }
    """

    private struct Libraries {
        let core: URL
        let client: URL
    }

    private static let librariesResult: Result<Libraries, any Error> = Result {
        let target = ["-target", "arm64-apple-macos15.0"]
        let moduleDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("\(moduleName)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: moduleDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: moduleDirectory) }
        let core = try FixtureCompiler.shared.dynamicLibrary(
            named: coreModuleName,
            language: .swift,
            source: coreSource,
            arguments: target + ["-enable-library-evolution", "-emit-module", "-emit-module-path", moduleDirectory.appendingPathComponent("\(coreModuleName).swiftmodule").path]
        )
        let coreDirectory = core.deletingLastPathComponent().path
        let client = try FixtureCompiler.shared.dynamicLibrary(
            named: moduleName,
            language: .swift,
            source: source,
            arguments: target + ["-I", moduleDirectory.path, "-L", coreDirectory, "-l\(coreModuleName)", "-Xlinker", "-rpath", "-Xlinker", coreDirectory]
        )
        return Libraries(core: core, client: client)
    }

    /// Where the file of the client looks for the core library, which
    /// nothing in its own path tells.
    static func searchPaths() throws -> [DependencySearchPath] {
        [.machOFile(path: try librariesResult.get().core.path), .systemDyldSharedCache]
    }

    static func machOFile() throws -> MachOFile {
        try HostSlice.machOFile(at: try librariesResult.get().client)
    }

    static func coreMachOFile() throws -> MachOFile {
        try HostSlice.machOFile(at: try librariesResult.get().core)
    }

    static func loadedImage() throws -> MachOImage {
        try loadedImage(of: librariesResult.get().client)
    }

    static func loadedCoreImage() throws -> MachOImage {
        _ = try loadedImage()
        return try loadedImage(of: librariesResult.get().core)
    }

    private static func loadedImage(of libraryURL: URL) throws -> MachOImage {
        _ = libraryURL.path.withCString { dlopen($0, RTLD_NOW) }
        return try #require(MachOImage(name: libraryURL.deletingPathExtension().lastPathComponent), "the probe library did not load in-process: \(dlerror().map { String(cString: $0) } ?? "")")
    }
}
