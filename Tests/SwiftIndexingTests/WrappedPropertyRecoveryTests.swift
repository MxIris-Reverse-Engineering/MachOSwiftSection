import Foundation
import Testing
import MachOKit
import MachOFoundation
@_spi(Internals) import Demangling
import MachOSwiftSection
@_spi(Support) @testable import SwiftDeclaration
@_spi(Support) @testable import SwiftIndexing
import OrderedCollections
import SwiftSectionFixtureSupport

/// Two modules compiled on the fly, each carrying a class (a struct-only
/// fixture dylib has no `__DATA` segment and MachOKit before 0.52.103 mis-walked
/// its chained-fixup pages):
///
/// - `ProbeWrapperKit` defines the wrappers — two public, one internal —
///   and uses them itself, with every symbol kept.
/// - `ProbeWrapperClient` links the kit, uses its public wrappers, and is
///   linked with `-x`, so its internal properties lose their accessor
///   symbols the way a shipped framework's do.
///
/// A separate type on purpose: a `@Suite(.enabled(if:))` condition that
/// reads a static of the suite it decorates is a circular macro reference.
enum WrappedPropertyFixture {
    private enum WorkingDirectoryCleanup {
        nonisolated(unsafe) static var directories: [URL] = []
        static let registration: Void = {
            atexit {
                for directory in WorkingDirectoryCleanup.directories {
                    try? FileManager.default.removeItem(at: directory)
                }
            }
        }()
    }

    private struct CompilationError: Error, CustomStringConvertible {
        let diagnostics: String
        var description: String { "wrapped-property fixture compilation failed:\n\(diagnostics)" }
    }

    static let kitModuleName = "ProbeWrapperKit"
    static let clientModuleName = "ProbeWrapperClient"

    private static let kitSource = """
    public final class KitAnchor {}

    @propertyWrapper
    public struct Boxed<Value> {
        public var wrappedValue: Value
        public var projectedValue: Boxed<Value> { self }
        public init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
    }

    @propertyWrapper
    public struct Tagged<Tag, Value> {
        public var wrappedValue: Value
        public init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
    }

    @propertyWrapper
    struct Hidden {
        var wrappedValue: Int
        init(wrappedValue: Int) { self.wrappedValue = wrappedValue }
    }

    public struct Owner {
        @Hidden var secret: Int = 1
        @Boxed public var label: String = ""
        public init() {}
    }

    extension Optional {
        public var wrappedValue: Any? { self }
    }

    public struct OptionalStorage {
        var _highlighted: Bool?
        var _phase: String?
        public var phase: String? { _phase }
        public init() {}
    }
    """

    private static let clientSource = """
    import ProbeWrapperKit

    public final class ClientAnchor {}

    public struct Panel {
        @Boxed public var title: String = ""
        @Boxed var subtitle: String = ""
        @Tagged<String, Int> var count: Int = 0
        var _manual: Int = 0
        var manual: Int { _manual }
        public init() {}
    }
    """

    struct Products {
        let kitURL: URL
        let clientURL: URL
    }

    static let compilationResult: Result<Products, any Error> = {
        Result {
            let workingDirectory = FileManager.default.temporaryDirectory
                .appendingPathComponent("WrappedPropertyFixture-\(UUID().uuidString)")
            _ = WorkingDirectoryCleanup.registration
            WorkingDirectoryCleanup.directories.append(workingDirectory)
            try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
            let kitSourceURL = workingDirectory.appendingPathComponent("Kit.swift")
            let clientSourceURL = workingDirectory.appendingPathComponent("Client.swift")
            try kitSource.write(to: kitSourceURL, atomically: true, encoding: .utf8)
            try clientSource.write(to: clientSourceURL, atomically: true, encoding: .utf8)
            let kitURL = workingDirectory.appendingPathComponent("lib\(kitModuleName).dylib")
            let clientURL = workingDirectory.appendingPathComponent("lib\(clientModuleName).dylib")
            // The kit's install name is its absolute path, so the client's
            // load command resolves both in-process (`dlopen`) and offline
            // (the file locator registers the file under that name).
            try run(swiftcArguments: [
                "-O", "-emit-library", "-emit-module", "-module-name", kitModuleName,
                "-target", "arm64-apple-macosx15.0",
                "-Xlinker", "-install_name", "-Xlinker", kitURL.path,
                kitSourceURL.path, "-o", kitURL.path,
            ])
            try run(swiftcArguments: [
                "-O", "-emit-library", "-module-name", clientModuleName,
                "-target", "arm64-apple-macosx15.0",
                "-I", workingDirectory.path, "-L", workingDirectory.path, "-l\(kitModuleName)",
                // Strip local symbols: internal accessors vanish, exports stay.
                "-Xlinker", "-x",
                clientSourceURL.path, "-o", clientURL.path,
            ])
            return Products(kitURL: kitURL, clientURL: clientURL)
        }
    }()

    private static func run(swiftcArguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["swiftc"] + swiftcArguments
        let standardErrorPipe = Pipe()
        process.standardError = standardErrorPipe
        try process.run()
        // Drain before waiting, or a long diagnostic deadlocks both sides.
        let diagnosticsData = standardErrorPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CompilationError(diagnostics: String(decoding: diagnosticsData, as: UTF8.self))
        }
    }

    static func machOFile(at url: URL) throws -> MachOFile {
        try HostSlice.machOFile(at: url)
    }

    /// Loads both dylibs into the test process (the kit first, so the
    /// client's load command resolves) and returns the client's image.
    static func loadedClientImage() throws -> MachOImage {
        let products = try compilationResult.get()
        _ = products.kitURL.path.withCString { dlopen($0, RTLD_LAZY) }
        _ = products.clientURL.path.withCString { dlopen($0, RTLD_LAZY) }
        return try #require(MachOImage(name: "lib\(clientModuleName)"), "the client dylib did not load in-process")
    }

    /// The indexed definition named `typeName` in an image, or a failure.
    static func indexedTypeDefinition(named typeName: String, in machO: some MachOSwiftSectionRepresentableWithCache, dependencySearchPaths: [DependencySearchPath] = [.systemDyldSharedCache]) async throws -> TypeDefinition {
        let indexer = SwiftDeclarationIndexer(configuration: .init(showCImportedTypes: false, dependencySearchPaths: dependencySearchPaths), eventHandlers: [], in: machO)
        try await indexer.prepare()
        let definition = try #require(indexer.allTypeDefinitions.values.first { $0.typeName.name.hasSuffix(".\(typeName)") }, "no type named \(typeName)")
        try definition.index(in: machO)
        return definition
    }
}

/// `TypeDefinition.wrappedProperties` is recovered at index time from the
/// compiler-synthesized `_x` / `$x`: a stored `_x` whose type has
/// `wrappedValue` accessors — in this image's own symbols, or exported by
/// an image the dependency closure reaches — is a wrapper's storage. When
/// `x` still has accessors it is the declared member; when they are
/// stripped the declaration is synthesized from the wrapper's `wrappedValue`
/// type with the field's generic arguments substituted.
@Suite(.serialized)
struct WrappedPropertyRecoveryTests {
    private func attributeSpelling(of wrappedProperty: WrappedPropertyDefinition) -> String {
        wrappedProperty.attributeTypeNode.print(using: .default)
    }

    private func synthesizedDeclaredType(of wrappedProperty: WrappedPropertyDefinition) -> (type: String, hasSetter: Bool)? {
        guard case .synthesized(let declaredTypeNode, let hasSetter) = wrappedProperty.origin else { return nil }
        return (declaredTypeNode.print(using: .default), hasSetter)
    }

    @Test func aWrapperDefinedInTheSameImageIsRecognizedThroughItsOwnSymbolsEvenWhenInternal() async throws {
        let products = try WrappedPropertyFixture.compilationResult.get()
        let owner = try await WrappedPropertyFixture.indexedTypeDefinition(named: "Owner", in: try WrappedPropertyFixture.machOFile(at: products.kitURL))

        let byName = Dictionary(uniqueKeysWithValues: owner.wrappedProperties.map { ($0.name, $0) })
        #expect(Set(byName.keys) == ["secret", "label"])
        // The internal wrapper's `wrappedValue` accessors are local symbols
        // the kit keeps, so `secret` is recognized; its accessors are kept
        // too, so it is the declared member.
        let secret = try #require(byName["secret"])
        #expect(secret.backingFieldName == "_secret")
        #expect(secret.projectionName == "$secret")
        if case .declaredMember = secret.origin {} else { Issue.record("secret should be a declared member") }
        #expect(attributeSpelling(of: secret) == "ProbeWrapperKit.Hidden")
        // `Boxed<String>` behind `label: String`: one argument equal to the
        // wrapped type, so the attribute is bare.
        let label = try #require(byName["label"])
        #expect(attributeSpelling(of: label) == "ProbeWrapperKit.Boxed")
        // The model keeps what the binary has; only the interface hides it.
        #expect(owner.fields.contains { $0.name == "_secret" })
    }

    /// The kit extends `Swift.Optional` with a `wrappedValue`, as SwiftUICore
    /// does. That makes no property wrapper of `Optional`: `_highlighted` and
    /// the `_phase` behind a computed `phase` stay the stored properties they
    /// are (issue #139).
    @Test func anOptionalFieldIsNoWrapperStorageWhereOptionalHasAWrappedValueExtension() async throws {
        let products = try WrappedPropertyFixture.compilationResult.get()
        let optionalStorage = try await WrappedPropertyFixture.indexedTypeDefinition(named: "OptionalStorage", in: try WrappedPropertyFixture.machOFile(at: products.kitURL))
        #expect(optionalStorage.fields.map(\.name) == ["_highlighted", "_phase"])
        #expect(optionalStorage.wrappedProperties.map(\.name) == [])
    }

    @Test func aWrapperFromAnotherImageIsRecognizedThroughThatImagesExports() async throws {
        let products = try WrappedPropertyFixture.compilationResult.get()
        let panel = try await WrappedPropertyFixture.indexedTypeDefinition(
            named: "Panel",
            in: try WrappedPropertyFixture.machOFile(at: products.clientURL),
            dependencySearchPaths: [.machOFile(path: products.kitURL.path), .systemDyldSharedCache]
        )
        try assertPanelRecovery(panel)
    }

    @Test func theInProcessReaderRecoversTheSameProperties() async throws {
        let clientImage = try WrappedPropertyFixture.loadedClientImage()
        let panel = try await WrappedPropertyFixture.indexedTypeDefinition(named: "Panel", in: clientImage)
        try assertPanelRecovery(panel)
    }

    /// Without the kit on any search path, the client's `_title` is just a
    /// stored field of an unknown type: no wrapper is recognized and nothing
    /// is synthesized — an honest "unknown", never a guess.
    @Test func aWrapperNoSearchPathReachesIsNotRecognized() async throws {
        let products = try WrappedPropertyFixture.compilationResult.get()
        let panel = try await WrappedPropertyFixture.indexedTypeDefinition(
            named: "Panel",
            in: try WrappedPropertyFixture.machOFile(at: products.clientURL),
            dependencySearchPaths: []
        )
        #expect(panel.wrappedProperties.isEmpty)
    }

    private func assertPanelRecovery(_ panel: TypeDefinition) throws {
        let byName = Dictionary(uniqueKeysWithValues: panel.wrappedProperties.map { ($0.name, $0) })
        #expect(Set(byName.keys) == ["title", "subtitle", "count"], "\(byName.keys)")
        // `title` is public: its accessors are exported and survive `-x`.
        let title = try #require(byName["title"])
        if case .declaredMember = title.origin {} else { Issue.record("title should be a declared member") }
        #expect(attributeSpelling(of: title) == "ProbeWrapperKit.Boxed")
        // `subtitle` is internal: its accessors are stripped, so the
        // declaration comes from `Boxed<String>.wrappedValue: Value` with
        // `Value := String`; `wrappedValue` is a `var`, so it is settable.
        let subtitle = try #require(byName["subtitle"])
        let subtitleDeclaration = try #require(synthesizedDeclaredType(of: subtitle), "subtitle should be synthesized")
        #expect(subtitleDeclaration.type == "Swift.String")
        #expect(subtitleDeclaration.hasSetter == true)
        #expect(attributeSpelling(of: subtitle) == "ProbeWrapperKit.Boxed")
        // `count` is wrapped by a two-parameter wrapper: the attribute keeps
        // both arguments, and `Value` is the second of them.
        let count = try #require(byName["count"])
        let countDeclaration = try #require(synthesizedDeclaredType(of: count), "count should be synthesized")
        #expect(countDeclaration.type == "Swift.Int")
        #expect(attributeSpelling(of: count) == "ProbeWrapperKit.Tagged<Swift.String, Swift.Int>")
        // A hand-written `_manual` / `manual` pair: `Int` is no wrapper.
        #expect(byName["manual"] == nil)
    }
}

/// The node-level rule that decides how a recovered wrapper attribute is
/// spelled, pinned on hand-built trees.
struct WrappedPropertyAttributeSpellingTests {
    private static let intStructureNode = Node.createTransient(kind: .structure, children: [
        Node.createTransient(kind: .module, text: "Swift"),
        Node.createTransient(kind: .identifier, text: "Int"),
    ])

    private static let wrapperNominalTypeNode = Node.createTransient(kind: .type, child: Node.createTransient(kind: .structure, children: [
        Node.createTransient(kind: .module, text: "ProbeWrapperKit"),
        Node.createTransient(kind: .identifier, text: "Box"),
    ]))

    /// `() -> sending Swift.Int`, or `() -> Swift.Int`.
    private static func functionTypeNode(sendingResult: Bool) -> Node {
        var children: [Node] = sendingResult ? [Node.createTransient(kind: .sendingResultFunctionType)] : []
        children.append(Node.createTransient(kind: .argumentTuple, child: Node.createTransient(kind: .type, child: Node.createTransient(kind: .tuple))))
        children.append(Node.createTransient(kind: .returnType, child: Node.createTransient(kind: .type, child: intStructureNode)))
        return Node.createTransient(kind: .type, child: Node.createTransient(kind: .functionType, children: children))
    }

    /// The wrapper's generic argument comes from the field record, which
    /// keeps `sending` in a function type nested in the bound type; the
    /// property's type comes from its getter's symbol, which leaves `sending`
    /// out of the declaration's own function type. The argument is the
    /// property's type all the same, so the attribute stays bare
    /// (`@Box var make: () -> sending Int`).
    @Test func anArgumentDifferingOnlyInSendingLeavesTheAttributeBare() {
        let fieldTypeNode = Node.createTransient(kind: .type, child: Node.createTransient(kind: .boundGenericStructure, children: [
            Self.wrapperNominalTypeNode,
            Node.createTransient(kind: .typeList, child: Self.functionTypeNode(sendingResult: true)),
        ]))
        let attributeTypeNode = WrappedPropertyRecovery.attributeTypeNode(
            fieldTypeNode: fieldTypeNode,
            wrapperNominalTypeNode: Self.wrapperNominalTypeNode,
            wrappedPropertyTypeNode: Self.functionTypeNode(sendingResult: false)
        )
        #expect(attributeTypeNode == Self.wrapperNominalTypeNode)
    }

    /// `sending` is all that is set aside: an argument of another type keeps
    /// the attribute's arguments.
    @Test func anArgumentOfAnotherTypeKeepsTheArguments() {
        let fieldTypeNode = Node.createTransient(kind: .type, child: Node.createTransient(kind: .boundGenericStructure, children: [
            Self.wrapperNominalTypeNode,
            Node.createTransient(kind: .typeList, child: Self.functionTypeNode(sendingResult: true)),
        ]))
        let stringTypeNode = Node.createTransient(kind: .type, child: Node.createTransient(kind: .structure, children: [
            Node.createTransient(kind: .module, text: "Swift"),
            Node.createTransient(kind: .identifier, text: "String"),
        ]))
        let attributeTypeNode = WrappedPropertyRecovery.attributeTypeNode(
            fieldTypeNode: fieldTypeNode,
            wrapperNominalTypeNode: Self.wrapperNominalTypeNode,
            wrappedPropertyTypeNode: stringTypeNode
        )
        #expect(attributeTypeNode == fieldTypeNode)
    }
}
