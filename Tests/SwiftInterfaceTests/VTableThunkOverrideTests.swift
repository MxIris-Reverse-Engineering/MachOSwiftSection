import Foundation
import Testing
import MachOKit
import MachOFoundation
@_spi(Support) @testable import SwiftDeclaration
@_spi(Support) @testable import SwiftIndexing
@_spi(Support) import SwiftInterface
@_spi(Support) import SwiftPrinting
import Semantic
import OrderedCollections
@_spi(Internals) import SwiftSymbols
import SwiftSectionFixtureSupport

/// An override whose ABI differs from the method it overrides — a generic
/// superclass bound to a concrete type, a parameter made optional — is
/// dispatched through a vtable thunk (`…TV`), and the thunk is what the
/// override descriptor points to. The thunk's symbol was not read as the
/// overriding member, so the member lost its `override`; one without a vtable
/// entry of its own was printed `final`, the opposite of what the source says
/// (Xcode 27.3's `IDENoticeNavigator.outlineViewCoordinator(_:defaultExpansionStateFor:)`).
@Suite(.serialized)
struct VTableThunkOverrideTests {
    private static let moduleName = "VTableThunkOverrideFixture"

    /// Binding a generic superclass gives an override no vtable entry of its
    /// own, and such a one read as `final`. Widening a parameter gives it one,
    /// and that read as a method that overrides nothing.
    private static let source = """
    open class Holder<Element> {
        public init() {}
        open func store(_ element: Element) {}
        open func load() -> Element? { nil }
        open func wait(for element: Element) async -> Int { 0 }
        open var current: Element? { get { nil } set {} }
        open subscript(at element: Element) -> Int { 0 }
        open class func make(_ element: Element) -> Int { 0 }
        open func untouched() {}
    }

    public class PublicHolder: Holder<Int> {
        public override func store(_ element: Int) { print("store", element) }
        public override func load() -> Int? { 1 }
        public override func wait(for element: Int) async -> Int { element }
        public override var current: Int? { get { 3 } set { print(newValue as Any) } }
        public override subscript(at element: Int) -> Int { element }
        public override class func make(_ element: Int) -> Int { element }
        public func plain(_ element: Int) { print("plain", element) }
        public final func settled(_ element: Int) { print("settled", element) }
    }

    public class DeeperHolder: PublicHolder {
        public override func store(_ element: Int) { print("deeper", element) }
    }

    class InternalHolder: Holder<Int> {
        override func store(_ element: Int) { print("internal store", element) }
        override func load() -> Int? { 1 }
        override func wait(for element: Int) async -> Int { element }
        override var current: Int? { get { 3 } set { print(newValue as Any) } }
        override subscript(at element: Int) -> Int { element }
        override class func make(_ element: Int) -> Int { element }
        func plain(_ element: Int) { print("internal plain", element) }
        final func settled(_ element: Int) { print("internal settled", element) }
        final var settledCount: Int { 4 }
    }

    public class Animal { public init() {} }
    public class Dog: Animal {}

    open class Shelter {
        public init() {}
        public init(count: Int) {}
        open func admit(_ dog: Dog, _ count: Int) { print("admit", dog, count) }
        open func oldest() -> Dog? { nil }
        open func search(_ count: Int) async -> Int { 0 }
        open func close() {}
        public dynamic func exchange(_ count: Int) {}
    }

    /// Widens what its superclass takes: another type, an optional.
    class WideShelter: Shelter {
        override init() { super.init() }
        override init(count: Int?) { super.init() }
        override func admit(_ animal: Animal, _ count: Int?) { print("animal", animal, count as Any) }
        override func oldest() -> Dog { Dog() }
        override func search(_ count: Int?) async -> Int { count ?? 0 }
        dynamic override func exchange(_ count: Int?) { print("exchange", count as Any) }
        override func close() { print("close") }
        func plain(_ count: Int?) { print("plain", count as Any) }
        final func settled(_ count: Int?) { print("settled", count as Any) }
    }

    /// Overrides two vtable entries: `Shelter`'s through a thunk, and the one
    /// `WideShelter` added for its own `admit(_:_:)` directly.
    class DeeperShelter: WideShelter {
        override func admit(_ animal: Animal, _ count: Int?) { print("deeper", animal, count as Any) }
    }

    public func makeHolder() -> Holder<Int> { InternalHolder() }
    public func makeShelter() -> Shelter { DeeperShelter(count: nil) }
    """

    /// Five empty bodies, which the linker folds onto one address. Only two
    /// of them override, and all the override descriptors give is the address.
    private static let foldedSource = """
    open class Host {
        public init() {}
        open func middle() { print("middle") }
        open func penultimate() { print("penultimate") }
    }

    class FoldedHost: Host {
        final func about() {}
        override func middle() {}
        final func nearby() {}
        override func penultimate() {}
        final func zealous() {}
        // Without a vtable of its own, the class could not tell a `final` one.
        func ordinary() { print("ordinary") }
    }

    public func makeHost() -> Host { FoldedHost() }
    """

    private func builder(moduleName: String = moduleName, source: String = source, arguments: [String] = []) async throws -> SwiftInterfaceBuilder<MachOFile> {
        let libraryURL = try FixtureCompiler.shared.dynamicLibrary(
            named: moduleName,
            language: .swift,
            source: source,
            arguments: ["-swift-version", "5", "-Onone"] + arguments
        )
        let builder = try SwiftInterfaceBuilder(configuration: SwiftInterfaceBuilderConfiguration(), eventHandlers: [], in: HostSlice.machOFile(at: libraryURL))
        try await builder.prepare()
        return builder
    }

    /// The keywords in front of the one declaration of `className`'s body that
    /// `member` starts.
    private func modifiers(of member: String, inClass className: String, of interface: String) throws -> [String] {
        let lines = interface.split(separator: "\n", omittingEmptySubsequences: false)
        let start = try #require(lines.firstIndex { $0.hasPrefix("class \(className):") }, "\(interface)")
        let end = try #require(lines[start...].firstIndex { $0 == "}" }, "\(interface)")
        let declarations = lines[start ... end].filter { " \($0)".contains(" \(member)") }
        try #require(declarations.count == 1, "\(declarations.count) declarations of \(member) in \(className):\n\(interface)")
        let declaration = try #require(declarations.first)
        let memberStart = try #require(declaration.range(of: member)).lowerBound
        return declaration[..<memberStart].split(separator: " ").map(String.init)
    }

    private static let members: [(className: String, member: String, modifiers: [String])] = [
        // A generic superclass bound to a concrete type.
        ("InternalHolder", "func store(", ["override"]),
        ("InternalHolder", "func load(", ["override"]),
        ("InternalHolder", "func wait(", ["override"]),
        ("InternalHolder", "var current:", ["override"]),
        ("InternalHolder", "subscript(", ["override"]),
        ("InternalHolder", "func make(", ["override", "class"]),
        ("PublicHolder", "func store(", ["override"]),
        ("PublicHolder", "func load(", ["override"]),
        ("PublicHolder", "func wait(", ["override"]),
        ("PublicHolder", "var current:", ["override"]),
        ("PublicHolder", "subscript(", ["override"]),
        ("PublicHolder", "func make(", ["override", "class"]),
        ("DeeperHolder", "func store(", ["override"]),
        // A parameter of a wider type, which adds a vtable entry, or a result
        // of a narrower one.
        ("WideShelter", "func admit(", ["override"]),
        ("WideShelter", "func oldest(", ["override"]),
        ("WideShelter", "func search(", ["override"]),
        ("WideShelter", "func exchange(", ["dynamic", "override"]),
        ("DeeperShelter", "func admit(", ["override"]),
        ("WideShelter", "init(count:", ["override"]),
        // Overrides that need no thunk.
        ("WideShelter", "func close(", ["override"]),
        ("WideShelter", "init()", ["override"]),
        // A `final` member stays one, and one that is neither stays plain.
        ("InternalHolder", "func settled(", ["final"]),
        ("InternalHolder", "var settledCount:", ["final"]),
        ("PublicHolder", "func settled(", ["final"]),
        ("WideShelter", "func settled(", ["final"]),
        ("InternalHolder", "func plain(", []),
        ("PublicHolder", "func plain(", []),
        ("WideShelter", "func plain(", []),
    ]

    @Test func overridesDispatchedThroughAThunkPrintOverride() async throws {
        let interface = try await builder().printRoot().string
        for (className, member, modifiers) in Self.members {
            let printedModifiers = try self.modifiers(of: member, inClass: className, of: interface)
            #expect(printedModifiers == modifiers, "\(className).\(member)")
        }
    }

    /// A member with a vtable entry of its own is called through that one
    /// wherever its class is named; the entry it overrides through a thunk
    /// must not take its place.
    @Test func aMemberKeepsTheVTableSlotItIsCalledThrough() async throws {
        let builder = try await builder()
        // Printing indexes every definition.
        _ = try await builder.printRoot()
        func slot(ofMethod name: String, inClass className: String) throws -> Int {
            let typeDefinition = try #require(builder.indexer.allTypeDefinitions.values.first { $0.typeName.name.hasSuffix(".\(className)") })
            return try #require(typeDefinition.functions.first { $0.name == name }?.vtableOffset)
        }
        let overriddenSlot = try slot(ofMethod: "admit", inClass: "Shelter")
        let ownSlot = try slot(ofMethod: "admit", inClass: "WideShelter")
        #expect(ownSlot != overriddenSlot)
        #expect(try slot(ofMethod: "admit", inClass: "DeeperShelter") == ownSlot)
        // No entry of its own: the one it overrides is the one it has.
        #expect(try slot(ofMethod: "store", inClass: "InternalHolder") == slot(ofMethod: "store", inClass: "Holder"))
    }

    @Test func onlyTheOverridesAmongFoldedMembersPrintOverride() async throws {
        let builder = try await builder(moduleName: "FoldedOverrideFixture", source: Self.foldedSource, arguments: ["-Xlinker", "-deduplicate"])
        let interface = try await builder.printRoot().string
        let foldedHost = try #require(builder.indexer.allTypeDefinitions.values.first { $0.typeName.name.hasSuffix(".FoldedHost") })
        let emptyFunctions = foldedHost.functions.filter { $0.name != "ordinary" }
        try #require(emptyFunctions.count == 5)
        try #require(Set(emptyFunctions.map(\.symbol.offset)).count == 1, "the linker did not fold the empty bodies, and nothing is tested")
        for (member, modifiers) in [
            ("func about()", ["final"]),
            ("func middle()", ["override"]),
            ("func nearby()", ["final"]),
            ("func penultimate()", ["override"]),
            ("func zealous()", ["final"]),
        ] {
            let printedModifiers = try self.modifiers(of: member, inClass: "FoldedHost", of: interface)
            #expect(printedModifiers == modifiers, "\(member)")
        }
    }
}
