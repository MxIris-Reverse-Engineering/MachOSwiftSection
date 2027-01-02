import Foundation
import Testing
import MachOKit
import MachOFoundation
@_spi(Support) @testable import SwiftDeclaration
@_spi(Support) @testable import SwiftIndexing
@_spi(Support) import SwiftInterface
@_spi(Support) import SwiftPrinting
import SwiftInspection
import SwiftSymbols
import Semantic
import OrderedCollections
import SwiftSectionFixtureSupport

/// Members that must not print `override`, or not without proof.
///
/// The linker folds identical functions onto one address, which is all an
/// override descriptor gives, and `strip -x` removes the name of an overriding
/// member while a `final` one beside it stays exported: a module built with
/// library evolution exports no overriding implementation at all. The `final`
/// member was then taken for the override, which reads like any other line and
/// says the opposite of the source.
@Suite(.serialized)
struct OverrideProofTests {
    private enum Variant: CaseIterable {
        case full
        /// `strip -x`: the exported names alone.
        case strippedLocals
        /// The local names, but for the method descriptor of the overridden
        /// methods: as where a superclass is in another image of a cache.
        case unnamedSuperclassMethods
    }

    private func interface(of moduleName: String, source: String, arguments: [String], variant: Variant) async throws -> (builder: SwiftInterfaceBuilder<MachOFile>, text: String) {
        let libraryURL = try FixtureCompiler.shared.dynamicLibrary(
            named: moduleName,
            language: .swift,
            source: source,
            arguments: ["-swift-version", "5", "-Xlinker", "-deduplicate"] + arguments
        )
        let variantURL = switch variant {
        case .full: libraryURL
        case .strippedLocals: try CompiledFixtureCopies.strippedCopy(of: libraryURL)
        case .unnamedSuperclassMethods: try CompiledFixtureCopies.patchedCopy(of: libraryURL) { bytes, _ in
                // `…yyFTq` turned into no suffix the demangler knows.
                for methodName in ["middle", "solo"] {
                    let name = Data("\(methodName.count)\(methodName)yyFTq".utf8)
                    let range = try #require(bytes.range(of: name), "no method descriptor symbol of \(methodName)")
                    bytes[bytes.index(before: range.upperBound)] = UInt8(ascii: "!")
                }
            }
        }
        let builder = try SwiftInterfaceBuilder(configuration: SwiftInterfaceBuilderConfiguration(), eventHandlers: [], in: HostSlice.machOFile(at: variantURL))
        try await builder.prepare()
        return (builder, try await builder.printRoot().string)
    }

    private func typeDefinition(named name: String, in builder: SwiftInterfaceBuilder<MachOFile>) throws -> TypeDefinition {
        try #require(builder.indexer.allTypeDefinitions.values.first { $0.typeName.name.hasSuffix(".\(name)") })
    }

    // MARK: - The same name is not enough

    private static let sameNameModule = "OverrideProofSameName"

    /// Every override has a `final` sibling with the same body: of other
    /// labels, of another number of parameters, of other types.
    private static let sameNameSource = """
    public class Animal { public init() {} }
    public class Dog: Animal {}
    public class Cat: Animal {}

    open class Base {
        public init() {}
        open func work(a: Int) { print("work", a) }
        open func tag(_ a: Int) { print("tag", a) }
        open func feed(_ dog: Dog) { print("feed", dog) }
        open func pour(_ count: Int) { print("pour", count) }
        open subscript(index: Int) -> Int { print("index", index); return 1 }
        public required init?(coder: Int) { print("coder", coder) }
    }

    public class Sub: Base {
        public override func work(a: Int) {}
        public final func work(b: Int) {}
        public override func tag(_ a: Int) {}
        public final func tag(_ a: Int, _ b: Int) {}
        public override func feed(_ dog: Dog) {}
        public final func feed(_ cat: Cat) {}
        public override func pour(_ count: Int) {}
        public final func pour(_ amount: Double) {}
        public override subscript(index: Int) -> Int { 0 }
        public final subscript(index: Int, isReversed: Bool) -> Int { 0 }
        public required init?(coder: Int) { fatalError() }; public init(unsupported: Int) { fatalError() }
        public func ordinary() { print("ordinary") }
    }

    /// The superclass's parameter is the second of this one's, and both
    /// classes call their first one `A`.
    open class Box<Element> {
        public init() {}
        open func put(_ element: Element) { print("put") }
    }
    public class Pair<Key, Value>: Box<Value> {
        public final func put(_ key: Key) {}
        public override func put(_ value: Value) {}
        public func ordinary() { print("ordinary") }
    }
    """

    private static let overridesOfSameName = [
        "func work(a:", "func tag(_: Swift.Int)", "func feed(_: OverrideProofSameName.Dog)", "func pour(_: Swift.Int)", "subscript(_: Swift.Int) ->",
    ]

    private static let finalMembersOfSameName = [
        "func work(b:", "func tag(_: Swift.Int, _: Swift.Int)", "func feed(_: OverrideProofSameName.Cat)", "func pour(_: Swift.Double)", "subscript(_: Swift.Int, _: Swift.Bool) ->",
    ]

    private func sameNameInterface(_ variant: Variant) async throws -> (builder: SwiftInterfaceBuilder<MachOFile>, text: String) {
        try await interface(of: Self.sameNameModule, source: Self.sameNameSource, arguments: ["-O", "-enable-library-evolution"], variant: variant)
    }

    @Test func theSignatureTellsAnOverrideFromItsFoldedSiblings() async throws {
        let (builder, interface) = try await sameNameInterface(.full)
        let functions = try typeDefinition(named: "Sub", in: builder).functions.filter { $0.name != "ordinary" }
        try #require(functions.count == 8)
        try #require(Set(functions.map(\.symbol.offset)).count == 1, "the linker did not fold the empty bodies, and nothing is tested")
        for member in Self.overridesOfSameName {
            #expect(try declarationModifiers(of: member, inClass: "Sub", of: interface) == ["override"], "\(member)")
        }
        for member in Self.finalMembersOfSameName {
            #expect(try declarationModifiers(of: member, inClass: "Sub", of: interface) == ["final"], "\(member)")
        }
        #expect(try declarationModifiers(of: "init?(coder:", inClass: "Sub", of: interface) == ["override"])
        #expect(try declarationModifiers(of: "init(unsupported:", inClass: "Sub", of: interface) == [])
    }

    /// Without the overriding members' names, their siblings are alone at the
    /// address, and override nothing still.
    @Test func aStrippedOverrideLeavesItsSiblingNoOverride() async throws {
        let (_, interface) = try await sameNameInterface(.strippedLocals)
        for member in Self.overridesOfSameName {
            // Once, in the superclass.
            try #require(interface.components(separatedBy: " \(member)").count == 2, "\(member) kept its symbol, and nothing is tested")
        }
        for member in Self.finalMembersOfSameName {
            #expect(try !declarationModifiers(of: member, inClass: "Sub", of: interface).contains("override"), "\(member)")
        }
        // Other labels and another number of parameters rule it out; other
        // types do not, since an override may widen them.
        #expect(try declarationModifiers(of: "func work(b:", inClass: "Sub", of: interface) == ["final"])
        #expect(try declarationModifiers(of: "func tag(_: Swift.Int, _: Swift.Int)", inClass: "Sub", of: interface) == ["final"])
        #expect(try declarationModifiers(of: "func pour(_: Swift.Double)", inClass: "Sub", of: interface) == [])
        #expect(try declarationModifiers(of: "init?(coder:", inClass: "Sub", of: interface) == ["override"])
        #expect(try declarationModifiers(of: "init(unsupported:", inClass: "Sub", of: interface) == [])
    }

    @Test(arguments: [Variant.full, .strippedLocals])
    private func aParameterSpelledTheSameIsNoProof(variant: Variant) async throws {
        let (_, interface) = try await sameNameInterface(variant)
        #expect(try declarationModifiers(of: "func put(_: A)", inClass: "Pair", of: interface) == [])
    }

    // MARK: - No name of the overridden method

    private static let internalModule = "OverrideProofInternal"

    private static let internalSource = """
    public class InternalBase {
        public init() {}
        func middle() { print("middle") }
        func solo() { print("solo") }
    }

    public class FoldedSub: InternalBase {
        public final func about() {}
        override func middle() {}
        public final func nearby() {}
        override func solo() { print("overridden") }
        public func ordinary() { print("ordinary") }
        public final func settled() { print("settled") }
    }
    """

    private func internalInterface(_ variant: Variant) async throws -> String {
        try await interface(of: Self.internalModule, source: Self.internalSource, arguments: ["-Onone"], variant: variant).text
    }

    @Test func aNamedSuperclassMethodTellsTheFoldedMembersApart() async throws {
        let interface = try await internalInterface(.full)
        for (member, modifiers) in [("func about()", ["final"]), ("func middle()", ["override"]), ("func nearby()", ["final"]), ("func solo()", ["override"]), ("func settled()", ["final"])] {
            #expect(try declarationModifiers(of: member, inClass: "FoldedSub", of: interface) == modifiers, "\(member)")
        }
    }

    /// Three members at the address and one override: neither `override` nor
    /// `final` is known of any. A member alone at its address is the override
    /// while the image has its local names.
    @Test func anUnnamedSuperclassMethodLeavesTheFoldedMembersUndecided() async throws {
        let interface = try await internalInterface(.unnamedSuperclassMethods)
        for (member, modifiers) in [("func about()", []), ("func middle()", []), ("func nearby()", []), ("func solo()", ["override"]), ("func settled()", ["final"])] {
            #expect(try declarationModifiers(of: member, inClass: "FoldedSub", of: interface) == modifiers, "\(member)")
        }
    }

    /// The strip took the override itself: whoever is left at its address may
    /// be another member.
    @Test func aStrippedOverrideLeavesAnExportedMemberUndecided() async throws {
        let interface = try await internalInterface(.strippedLocals)
        try #require(!interface.contains("func middle()"))
        for (member, modifiers) in [("func about()", []), ("func nearby()", []), ("func settled()", ["final"])] {
            #expect(try declarationModifiers(of: member, inClass: "FoldedSub", of: interface) == modifiers, "\(member)")
        }
    }

    // MARK: - Vtable entries of an override's own

    private static let ownEntryModule = "OverrideProofOwnEntry"

    private static let ownEntrySource = """
    open class Runner {
        public init() {}
        open func run() throws { print("run") }
    }

    /// Throwing less gives `run()` a vtable entry of its own and needs no
    /// thunk: both entries lead to the method.
    public class SafeRunner: Runner {
        public override func run() { print("safe") }
    }

    public class DeeperRunner: SafeRunner {
        public override func run() { print("deeper") }
    }

    /// Not `Hashable`, so that no property descriptor says how far the
    /// subscript can be seen.
    public struct Key { public let raw: Int }

    open class ReadOnly {
        public init() {}
        open subscript(key: Key) -> Int { 0 }
    }

    /// The vtable entry of its own is the setter's.
    public class Settable: ReadOnly {
        var storage = 0
        public internal(set) override subscript(key: Key) -> Int { get { storage } set { storage = newValue } }
    }
    """

    private func ownEntryInterface() async throws -> (builder: SwiftInterfaceBuilder<MachOFile>, text: String) {
        try await interface(of: Self.ownEntryModule, source: Self.ownEntrySource, arguments: ["-Onone"], variant: .full)
    }

    @Test func anOverrideThatNoLongerThrowsPrintsOverride() async throws {
        let (builder, interface) = try await ownEntryInterface()
        #expect(try declarationModifiers(of: "func run()", inClass: "SafeRunner", of: interface) == ["override"])
        #expect(try declarationModifiers(of: "func run()", inClass: "DeeperRunner", of: interface) == ["override"])
        func slotOfRun(inClass className: String) throws -> Int {
            try #require(typeDefinition(named: className, in: builder).functions.first { $0.name == "run" }?.vtableOffset)
        }
        #expect(try slotOfRun(inClass: "SafeRunner") != slotOfRun(inClass: "Runner"))
        #expect(try slotOfRun(inClass: "DeeperRunner") == slotOfRun(inClass: "SafeRunner"))
    }

    /// A public subscript with an internal setter is not an internal one.
    @Test func aSettersVTableEntryIsNoEvidenceOfTheSubscriptsAccessLevel() async throws {
        let (builder, interface) = try await ownEntryInterface()
        #expect(try declarationModifiers(of: "subscript(_:", inClass: "Settable", of: interface) == ["override"])
        let subscriptDefinition = try #require(typeDefinition(named: "Settable", in: builder).subscripts.first)
        #expect(subscriptDefinition.accessLevel != .internal)
        #expect(subscriptDefinition.accessLevel != .nonpublic)
    }

    // MARK: - Generic overload folded onto a non-generic override

    private static let genericOverloadModule = "OverrideProofGenericOverload"

    private static let genericOverloadSource = """
    open class NonGenericBase {
        public init() {}
        open func work(_ value: Int) { print("base", value) }
    }

    public class GenericOverloadSub: NonGenericBase {
        public override func work(_ value: Int) {}
        public final func work<Tag>(_ value: Tag) {}
        public func ordinary() { print("ordinary") }
    }
    """

    @Test func aGenericOverloadCannotOverrideANonGenericMethod() async throws {
        let (builder, fullInterface) = try await self.interface(
            of: Self.genericOverloadModule,
            source: Self.genericOverloadSource,
            arguments: ["-O", "-enable-library-evolution"],
            variant: .full
        )
        let workFunctions = try typeDefinition(named: "GenericOverloadSub", in: builder).functions.filter { $0.name == "work" }
        try #require(workFunctions.count == 2)
        try #require(Set(workFunctions.map(\.symbol.offset)).count == 1, "the linker did not fold the empty bodies, and nothing is tested")
        #expect(try declarationModifiers(of: "func work(_: Swift.Int)", inClass: "GenericOverloadSub", of: fullInterface) == ["override"])
        #expect(try declarationModifiers(of: "func work<", inClass: "GenericOverloadSub", of: fullInterface) == ["final"])

        let (_, strippedInterface) = try await self.interface(
            of: Self.genericOverloadModule,
            source: Self.genericOverloadSource,
            arguments: ["-O", "-enable-library-evolution"],
            variant: .strippedLocals
        )
        #expect(try declarationModifiers(of: "func work<", inClass: "GenericOverloadSub", of: strippedInterface) == ["final"])
    }

    // MARK: - Initializer of a generic superclass with concrete parameters

    private static let genericSuperclassInitializerModule = "OverrideProofGenericSuperclassInit"

    private static let genericSuperclassInitializerSource = """
    open class GenericRecordBase<First, Second> {
        public required init(token: Int) throws { print("base", token) }
    }

    public class ConcreteRecordAction: GenericRecordBase<Int, String> {
        public required init(token: Int) throws { fatalError() }
        public init(fallback: Double) { fatalError() }
    }

    open class GenericParameterInitBase<Element> {
        public init(_ value: Element) { print("first") }
    }

    public class GenericParameterInitSub<Element>: GenericParameterInitBase<Element> {
        public override init(_ value: Element) { fatalError() }
        public init(_ count: Int) { fatalError() }
    }
    """

    @Test func aConcreteParameterInitializerOfAGenericSuperclassPrintsOverrideWhenStripped() async throws {
        let (_, strippedInterface) = try await self.interface(
            of: Self.genericSuperclassInitializerModule,
            source: Self.genericSuperclassInitializerSource,
            arguments: ["-O", "-enable-library-evolution"],
            variant: .strippedLocals
        )
        // An initializer's return type is always its own class (which names
        // the superclass's generic parameters on a generic superclass), so
        // concrete parameter types still uniquely prove the override.
        #expect(try declarationModifiers(of: "init(token:", inClass: "ConcreteRecordAction", of: strippedInterface) == ["override"])
        #expect(try declarationModifiers(of: "init(fallback:", inClass: "ConcreteRecordAction", of: strippedInterface) == [])
        // When the superclass initializer's own parameter names a generic type
        // parameter, an overloaded concrete initializer must not be mistaken
        // for the override in a stripped image.
        #expect(try !declarationModifiers(of: "init(_: Swift.Int)", inClass: "GenericParameterInitSub", of: strippedInterface).contains("override"))
    }
}
