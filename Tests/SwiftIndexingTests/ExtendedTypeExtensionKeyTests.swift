import Foundation
import Testing
import MachOKit
@_spi(Internals) import Demangling
@testable import MachOSwiftSection
@_spi(Support) @testable import SwiftDeclaration
@_spi(Support) @testable import SwiftIndexing
import OrderedCollections
import SwiftSectionFixtureSupport

/// A type declared inside an extension is filed under a synthetic extension of
/// the extended type, named from the extension descriptor's extended context.
/// IRGen writes `getSelfInterfaceType()` there: the bound `Optional<A>` for an
/// extension of a generic type, `Outer<A>.Inner` for one of a type nested in a
/// generic type. Every other producer — member symbols, a type's own
/// descriptor — names the unbound nominal, so a key kept bound split the
/// extended type in two: SwiftUI's private `Child` types of
/// `extension Optional where Wrapped: Commands` were listed under an extension
/// named `A?` beside `Swift.Optional`, and a type nested in a constrained
/// extension of a generic type of the same image never reached that type.
///
/// The extension's kind was read off the whole tree, so the first `enum`
/// anywhere in it won: `MutableBox<Optional<…>>` was filed as an enum
/// extension, and so was an extension of a struct nested in an enum.
@Suite
struct ExtendedTypeExtensionKeyTests {
    private static let fixtureSource = """
    public final class FixtureAnchor {}

    public protocol Content {}

    extension Optional where Wrapped: Content {
        public struct Child {
            public init() {}
        }
    }

    extension Optional {
        public func fixtureHelper() {}
    }

    public struct Container<Element> {
        public init() {}
    }

    extension Container where Element: Content {
        public struct Nested {
            public init() {}
        }
    }

    public struct Outer<Element> {
        public struct Inner {
            public init() {}
        }
    }

    extension Outer.Inner where Element: Content {
        public struct Deeper {
            public init() {}
        }
    }

    public final class Box<Value> {
        public init() {}
    }

    extension Box where Value == Int? {
        public struct Nested {
            public init() {}
        }
    }

    extension Unicode.Scalar {
        public struct Nested {
            public init() {}
        }
    }
    """

    private static func indexedFixture() async throws -> SwiftDeclarationIndexer<MachOFile> {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "ExtendedTypeExtensionKeyFixture",
            language: .swift,
            source: fixtureSource,
            arguments: ["-swift-version", "5", "-Onone", "-target", "arm64-apple-macosx15.0"]
        )
        let indexer = SwiftDeclarationIndexer(in: try HostSlice.machOFile(at: library))
        try await indexer.prepare()
        return indexer
    }

    private static func typeName(endingWith suffix: String, in indexer: SwiftDeclarationIndexer<MachOFile>) throws -> TypeName {
        try #require(indexer.allTypeDefinitions.keys.first { $0.name.hasSuffix(suffix) }, "no type named …\(suffix)")
    }

    private static func nestedTypeNames(under extensionName: ExtensionName, in indexer: SwiftDeclarationIndexer<MachOFile>) -> [String] {
        (indexer.typeExtensionDefinitions[extensionName] ?? []).flatMap(\.types).map(\.typeName.name)
    }

    private static func extensionNames(of indexer: SwiftDeclarationIndexer<MachOFile>) -> [String] {
        indexer.typeExtensionDefinitions.keys.map(\.name)
    }

    @Test func aTypeInAConstrainedExtensionOfAnotherModulesTypeJoinsItsOtherExtensions() async throws {
        let indexer = try await Self.indexedFixture()
        let optionalExtensionNames = indexer.typeExtensionDefinitions.keys.filter { $0.name == "Swift.Optional" }
        #expect(optionalExtensionNames.count == 1, "\(Self.extensionNames(of: indexer))")
        let optionalExtensionName = try #require(optionalExtensionNames.first)
        #expect(optionalExtensionName.kind == .type(.enum))
        #expect(Self.nestedTypeNames(under: optionalExtensionName, in: indexer).contains { $0.hasSuffix(".Child") }, "\(Self.extensionNames(of: indexer))")
        #expect(!Self.extensionNames(of: indexer).contains("A?"), "\(Self.extensionNames(of: indexer))")
    }

    @Test func aTypeInAConstrainedExtensionOfThisImagesGenericTypeIsFiledUnderThatType() async throws {
        let indexer = try await Self.indexedFixture()
        let container = try Self.typeName(endingWith: ".Container", in: indexer)
        #expect(Self.nestedTypeNames(under: container.extensionName, in: indexer).contains { $0.hasSuffix(".Nested") }, "\(Self.extensionNames(of: indexer))")
    }

    @Test func aTypeInAnExtensionOfATypeNestedInAGenericTypeIsFiledUnderThatType() async throws {
        let indexer = try await Self.indexedFixture()
        let inner = try Self.typeName(endingWith: ".Outer.Inner", in: indexer)
        #expect(Self.nestedTypeNames(under: inner.extensionName, in: indexer).contains { $0.hasSuffix(".Deeper") }, "\(Self.extensionNames(of: indexer))")
    }

    @Test func anExtensionOfAClassBoundToAnEnumIsFiledAsAClass() async throws {
        let indexer = try await Self.indexedFixture()
        let box = try Self.typeName(endingWith: ".Box", in: indexer)
        let extensionName = try #require(indexer.typeExtensionDefinitions.keys.first { $0 == box.extensionName }, "\(Self.extensionNames(of: indexer))")
        #expect(extensionName.kind == .type(.class))
        #expect(Self.nestedTypeNames(under: extensionName, in: indexer).contains { $0.hasSuffix(".Nested") }, "\(Self.nestedTypeNames(under: extensionName, in: indexer))")
    }

    /// `Unicode` is an enum and `Scalar` a struct in it. The type is another
    /// module's: an unconstrained extension of this image's own type is no
    /// context of its own, its nested types hang off the type's descriptor.
    @Test func anExtensionOfAStructNestedInAnEnumIsFiledAsAStruct() async throws {
        let indexer = try await Self.indexedFixture()
        let extensionName = try #require(indexer.typeExtensionDefinitions.keys.first { $0.name == "Swift.Unicode.Scalar" }, "\(Self.extensionNames(of: indexer))")
        #expect(extensionName.kind == .type(.struct))
        #expect(Self.nestedTypeNames(under: extensionName, in: indexer).contains { $0.hasSuffix(".Nested") })
    }

    // MARK: - Node.typeKind

    private static func identifier(_ text: String) -> Node {
        Node.createTransient(kind: .identifier, contents: .text(text))
    }

    private static let module = Node.createTransient(kind: .module, contents: .text("Fixture"))

    @Test func typeKindNamesTheOutermostNominalNotOneInItsContext() {
        let enumeration = Node.createTransient(kind: .enum, children: [Self.module, Self.identifier("Namespace")])
        let structure = Node.createTransient(kind: .structure, children: [enumeration, Self.identifier("Member")])
        #expect(Node.createTransient(kind: .type, child: structure).typeKind == .struct)
    }

    /// `Outer<Swift.Int>.Inner` without a `Type` around it: the bound
    /// context holds a `Type`, which a search for one would stop at.
    @Test func typeKindOfABareNominalIsItsOwnNotThatOfATypeInItsBoundContext() {
        let integer = Node.createTransient(kind: .structure, children: [
            Node.createTransient(kind: .module, contents: .text("Swift")),
            Self.identifier("Int"),
        ])
        let outer = Node.createTransient(kind: .enum, children: [Self.module, Self.identifier("Outer")])
        let boundOuter = Node.createTransient(kind: .boundGenericEnum, children: [
            Node.createTransient(kind: .type, child: outer),
            Node.createTransient(kind: .typeList, children: [Node.createTransient(kind: .type, child: integer)]),
        ])
        let inner = Node.createTransient(kind: .structure, children: [boundOuter, Self.identifier("Inner")])
        #expect(inner.typeKind == .struct)
    }

    @Test func typeKindNamesTheBoundNominalNotOneOfItsArguments() {
        let optional = Node.createTransient(kind: .enum, children: [
            Node.createTransient(kind: .module, contents: .text("Swift")),
            Self.identifier("Optional"),
        ])
        let integer = Node.createTransient(kind: .structure, children: [
            Node.createTransient(kind: .module, contents: .text("Swift")),
            Self.identifier("Int"),
        ])
        let boundOptional = Node.createTransient(kind: .boundGenericEnum, children: [
            Node.createTransient(kind: .type, child: optional),
            Node.createTransient(kind: .typeList, children: [Node.createTransient(kind: .type, child: integer)]),
        ])
        let box = Node.createTransient(kind: .class, children: [Self.module, Self.identifier("Box")])
        let boundBox = Node.createTransient(kind: .boundGenericClass, children: [
            Node.createTransient(kind: .type, child: box),
            Node.createTransient(kind: .typeList, children: [Node.createTransient(kind: .type, child: boundOptional)]),
        ])
        #expect(Node.createTransient(kind: .type, child: boundBox).typeKind == .class)
    }
}
