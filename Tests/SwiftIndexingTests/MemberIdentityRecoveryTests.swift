import Foundation
import Testing
import MachOKit
import MachOFoundation
@_spi(Internals) import Demangling
import MachOSwiftSection
@_spi(Support) @testable import SwiftDeclaration
@_spi(Support) @testable import SwiftIndexing
@_spi(Internals) import SwiftSymbols
import OrderedCollections
import SwiftSectionFixtureSupport

/// Members the index used to drop because it told them apart by too little
/// (2026-12-04 codebase audit, findings 3 and 4): by name and labels alone,
/// a hand-written overload passed for the member the compiler synthesizes
/// for a conformance; by name alone, the same-named private variables of
/// two files were one variable. The later cases are what that fix left open or
/// broke: a type in a generic context, an initializer told by its labels
/// alone, and a stored property beside a same-named private computed one.
@Suite
struct MemberIdentityRecoveryTests {
    private static func indexedDefinitions(of library: URL) async throws -> SwiftDeclarationIndexer<MachOFile> {
        let machOFile = try HostSlice.machOFile(at: library)
        let indexer = SwiftDeclarationIndexer(in: machOFile)
        try await indexer.prepare()
        return indexer
    }

    /// The definition named `typeName`, indexed: a definition's members are
    /// read on first use.
    private static func typeDefinition(named typeName: String, in indexer: SwiftDeclarationIndexer<MachOFile>) throws -> TypeDefinition {
        let definition = try #require(indexer.allTypeDefinitions.values.first { $0.typeName.name.hasSuffix(".\(typeName)") }, "no type named \(typeName)")
        try definition.index(in: indexer.machO)
        return definition
    }

    // MARK: - Synthesized members

    /// `Record` gets `init(from: Decoder)`, `encode(to: Encoder)` and `==`
    /// from the compiler, and declares an overload of each beside them.
    /// The overloads are no witnesses and appear in no conformance
    /// extension: dropped from the body, they were printed nowhere.
    /// `Tagged` conforms to a protocol of its own module that is also named
    /// `Hashable`; its `hash(into:)` is no witness of anything.
    private static let synthesizedMembersSource = """
    public final class FixtureAnchor {}

    public struct Payload {
        public init() {}
    }

    public struct Record: Codable, Hashable {
        public var value: Int
        public init(value: Int) { self.value = value }
        public init(from payload: Payload) { self.value = 0 }
        public static func == (left: Record, right: Int) -> Bool { left.value == right }
        public func encode(to payload: inout Payload) {}
    }

    public enum Custom {
        public protocol Hashable {}
    }

    public struct Tagged: Custom.Hashable {
        public init() {}
        public func hash(into hasher: inout Swift.Hasher) {}
    }
    """

    @Test func aHandWrittenOverloadOfASynthesizedMemberStaysInTheBody() async throws {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "SynthesizedMemberOverloadFixture",
            language: .swift,
            source: Self.synthesizedMembersSource,
            arguments: ["-swift-version", "5", "-Onone", "-target", "arm64-apple-macosx15.0"]
        )
        let indexer = try await Self.indexedDefinitions(of: library)

        let record = try Self.typeDefinition(named: "Record", in: indexer)
        let initializers = (record.allocators + record.constructors).map { $0.node.print(using: .default) }
        #expect(initializers.contains { $0.contains("init(from: SynthesizedMemberOverloadFixture.Payload)") }, "\(initializers)")
        #expect(!initializers.contains { $0.contains("Decoder") }, "the synthesized init(from:) stays in the body: \(initializers)")
        let equalityOperators = record.staticFunctions.filter { $0.name == "==" }.map { $0.node.print(using: .default) }
        #expect(equalityOperators.count == 1 && equalityOperators.first?.contains("Swift.Int") == true, "\(equalityOperators)")
        let encoders = record.functions.filter { $0.name == "encode" }.map { $0.node.print(using: .default) }
        #expect(encoders.count == 1 && encoders.first?.contains("Payload") == true, "\(encoders)")

        let tagged = try Self.typeDefinition(named: "Tagged", in: indexer)
        #expect(tagged.functions.contains { $0.name == "hash" }, "\(tagged.functions.map { $0.name })")
    }

    /// `Cursor` is declared in an extension of a generic type. The parameters
    /// of its `==` name it through the BOUND outer type (`Array<A>.Cursor`),
    /// the member's context through the unbound one, and the two read as
    /// different types: the body kept its `==` beside the conformance
    /// extension's.
    ///
    /// `Identifier` and `Key` declare an overload with the labels of a
    /// synthesized initializer and another parameter type. It is no witness,
    /// so dropping it from the body left it printed nowhere.
    ///
    /// `Bookmark`'s extension is constrained, so a signature stands in every
    /// spelling of its name too.
    private static let genericContextSource = """
    public final class FixtureAnchor {}

    extension Array {
        public struct Cursor: Equatable {
            public var index: Int
            public static func == (left: Cursor, right: Cursor) -> Bool { left.index == right.index }
            public func advance() -> Int { index + 1 }
        }
    }

    public protocol Marker {}

    public struct Pair<First, Second> {}

    extension Pair where First: Marker {
        public struct Bookmark: Equatable {
            public var index: Int
            public static func == (left: Bookmark, right: Bookmark) -> Bool { left.index == right.index }
            public func advance() -> Int { index + 1 }
        }
    }

    public struct Identifier: RawRepresentable {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public init(rawValue: Int) { self.rawValue = "\\(rawValue)" }
    }

    public struct Key: CodingKey {
        public var stringValue: String
        public var intValue: Int? { nil }
        public init?(stringValue: String) { self.stringValue = stringValue }
        public init?(intValue: Int) { return nil }
        public init(stringValue: Character) { self.stringValue = String(stringValue) }
    }
    """

    private static func genericContextIndexer() async throws -> SwiftDeclarationIndexer<MachOFile> {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "SynthesizedMemberContextFixture",
            language: .swift,
            source: genericContextSource,
            arguments: ["-swift-version", "5", "-Onone", "-target", "arm64-apple-macosx15.0"]
        )
        return try await indexedDefinitions(of: library)
    }

    @Test(arguments: ["Cursor", "Bookmark"])
    func theEqualityWitnessOfATypeInAGenericContextLeavesTheBody(typeName: String) async throws {
        let indexer = try await Self.genericContextIndexer()
        let typeDefinition = try Self.typeDefinition(named: typeName, in: indexer)
        #expect(typeDefinition.functions.contains { $0.name == "advance" }, "the type's members were read")
        let equalityOperators = typeDefinition.staticFunctions.filter { $0.name == "==" }.map { $0.node.print(using: .default) }
        #expect(equalityOperators.isEmpty, "\(equalityOperators)")
    }

    @Test func anOverloadOfARawValueOrCodingKeyInitializerStaysInTheBody() async throws {
        let indexer = try await Self.genericContextIndexer()

        let identifier = try Self.typeDefinition(named: "Identifier", in: indexer)
        let identifierInitializers = (identifier.allocators + identifier.constructors).map { $0.node.print(using: .default) }
        #expect(identifierInitializers.contains { $0.contains("init(rawValue: Swift.Int)") }, "\(identifierInitializers)")
        #expect(!identifierInitializers.contains { $0.contains("init(rawValue: Swift.String)") }, "the witness stays in the body: \(identifierInitializers)")

        let key = try Self.typeDefinition(named: "Key", in: indexer)
        let keyInitializers = (key.allocators + key.constructors).map { $0.node.print(using: .default) }
        #expect(keyInitializers.contains { $0.contains("init(stringValue: Swift.Character)") }, "\(keyInitializers)")
        #expect(!keyInitializers.contains { $0.contains("Swift.String)") || $0.contains("Swift.Int)") }, "a witness stays in the body: \(keyInitializers)")
    }

    /// An enum's cases are listed where a struct's stored properties are, and
    /// a case may share its name with a property. `title` was taken for the
    /// case's own accessors and printed nowhere.
    private static let enumCaseSource = """
    public final class FixtureAnchor {}

    public enum Section {
        case title
        case body
        public var title: String { "title" }
    }

    enum Keys: String, CodingKey {
        case rawValue
        case other
    }

    public func useKeys() -> String {
        Keys.other.rawValue + (Keys(rawValue: "other")?.stringValue ?? "")
    }
    """

    private static func enumCaseIndexer(arguments: [String] = []) async throws -> SwiftDeclarationIndexer<MachOFile> {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "EnumCaseNameFixture",
            language: .swift,
            source: enumCaseSource,
            arguments: ["-swift-version", "5", "-Onone", "-target", "arm64-apple-macosx15.0"] + arguments
        )
        return try await indexedDefinitions(of: library)
    }

    @Test func aPropertySharingItsNameWithACaseStaysAProperty() async throws {
        let indexer = try await Self.enumCaseIndexer()
        let section = try Self.typeDefinition(named: "Section", in: indexer)
        #expect(section.variables.map(\.name) == ["title"])
    }

    /// `case rawValue` is not the property that says what the raw type is.
    /// Read so, it said nothing, and the compiler's `init(rawValue:)` stayed
    /// in the body. The getter does say it; the linker leaves its symbol out
    /// here, as Foundation's own `CodingKeys` with such a case has none.
    @Test func aCaseNamedRawValueSaysNothingOfTheRawType() async throws {
        let getterSymbolName = "_$s19EnumCaseNameFixture4KeysO8rawValueSSvg"
        let stripListURL = FileManager.default.temporaryDirectory.appending(path: "EnumCaseNameFixture-strip-list.txt")
        try Data((getterSymbolName + "\n").utf8).write(to: stripListURL, options: .atomic)
        let indexer = try await Self.enumCaseIndexer(arguments: ["-Xlinker", "-non_global_symbols_strip_list", "-Xlinker", stripListURL.path])
        #expect(!indexer.machO.symbols.contains { $0.name == getterSymbolName }, "the fixture still has the getter's symbol")

        let keys = try Self.typeDefinition(named: "Keys", in: indexer)
        let initializers = (keys.allocators + keys.constructors).map { $0.node.print(using: .default) }
        #expect(!initializers.contains { $0.contains("rawValue") }, "\(initializers)")
    }

    // MARK: - Same-named private variables

    private static let firstCounterFile = """
    public final class FixtureAnchor {}

    private var counter = 1

    public func bumpFirstCounter() -> Int {
        counter += 1
        return counter
    }
    """

    private static let secondCounterFile = """
    private var counter = "second"

    public func bumpSecondCounter() -> String {
        counter += "!"
        return counter
    }
    """

    @Test func sameNamedPrivateGlobalsOfTwoFilesStayTwoVariables() async throws {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "SameNamedPrivateVariableFixture",
            language: .swift,
            sourceFiles: [
                FixtureSourceFile(name: "FirstCounter.swift", contents: Self.firstCounterFile),
                FixtureSourceFile(name: "SecondCounter.swift", contents: Self.secondCounterFile),
            ],
            arguments: ["-swift-version", "5", "-Onone", "-target", "arm64-apple-macosx15.0"]
        )
        let indexer = try await Self.indexedDefinitions(of: library)
        let counters = indexer.globalVariableDefinitions.filter { $0.name == "counter" }
        #expect(counters.count == 2, "\(counters.map { $0.node.print(using: .default) })")
    }

    /// Two files, each with a `private` member named `cache`: one a stored
    /// property of the type, the other a computed property of an extension —
    /// which, in the type's own module and unconstrained, mangles as a member
    /// of the type itself. Both orders, because the groups were told apart by
    /// the discriminator's hash: whichever came last took the field.
    private static func storeFile(typeName: String) -> String {
        """
        public final class \(typeName) {
            private lazy var cache: [Int] = [1]
            private var limit: Int = 1
            public init() {}
            public func bump() -> Int {
                cache.append(limit)
                limit += 1
                return cache.count
            }
        }
        """
    }

    private static func storeExtensionFile(typeName: String) -> String {
        """
        extension \(typeName) {
            private var cache: String { "computed" }
            private var limit: String { "computed" }
            public func describeComputed() -> String { cache + limit }
        }
        """
    }

    @Test(arguments: ["FirstStore", "SecondStore"])
    func aStoredPropertyKeepsItsAccessorsBesideASameNamedPrivateComputedOne(typeName: String) async throws {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "SameNamedPrivateMemberFixture",
            language: .swift,
            sourceFiles: [
                FixtureSourceFile(name: "Anchor.swift", contents: "public final class FixtureAnchor {}"),
                FixtureSourceFile(name: "Alpha.swift", contents: Self.storeFile(typeName: "FirstStore") + "\n" + Self.storeExtensionFile(typeName: "SecondStore")),
                FixtureSourceFile(name: "Beta.swift", contents: Self.storeExtensionFile(typeName: "FirstStore") + "\n" + Self.storeFile(typeName: "SecondStore")),
            ],
            arguments: ["-swift-version", "5", "-Onone", "-target", "arm64-apple-macosx15.0"]
        )
        let indexer = try await Self.indexedDefinitions(of: library)
        let store = try Self.typeDefinition(named: typeName, in: indexer)

        for propertyName in ["cache", "limit"] {
            let computed = store.variables.filter { $0.name == propertyName }.map { $0.node.print(using: .default) }
            #expect(computed.count == 1 && computed.first?.contains("Swift.String") == true, "\(propertyName): \(computed)")
            let field = try #require(store.fields.first { $0.name == propertyName })
            let accessors = field.accessors.map { $0.symbol.demangledNode.print(using: .default) }
            #expect(!accessors.isEmpty && !accessors.contains { $0.contains("Swift.String") }, "\(propertyName): \(accessors)")
        }
        let lazyField = try #require(store.fields.first { $0.name == "cache" })
        let lazyFieldType = await lazyField.accessorTypeNode?.print(using: .default)
        #expect(lazyFieldType == "Swift.Array<Swift.Int>")
    }

    /// The stored property's type is declared in a constrained extension: the
    /// field record and the accessor spell its name differently, neither says
    /// for certain that the two variables' types differ, and the computed one,
    /// having a setter, passed for the stored one. Within a container the
    /// containers are the same type and only what they hold differs.
    @Test(arguments: ["", "?"])
    func aStoredPropertyOfATypeInAConstrainedExtensionKeepsItsAccessors(suffix: String) async throws {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "SameNamedConstrainedExtensionTypeFixture",
            language: .swift,
            sourceFiles: [
                FixtureSourceFile(name: "Anchor.swift", contents: """
                public final class FixtureAnchor {}
                public protocol Marker {}
                extension Int: Marker {}
                public struct Box<Value> { public init() {} }
                extension Box where Value: Marker { public struct Inner { public init() {} } }
                """),
                FixtureSourceFile(name: "Alpha.swift", contents: """
                public final class Store {
                    private let cache: Box<Int>.Inner\(suffix) = Box<Int>.Inner()
                    public init() {}
                    public func describe() -> Box<Int>.Inner\(suffix) { cache }
                }
                """),
                FixtureSourceFile(name: "Beta.swift", contents: """
                extension Store {
                    private var cache: String\(suffix) { get { "computed" } set { print(newValue as Any) } }
                    public func describeComputed() -> String\(suffix) { cache = "x"; return cache }
                }
                """),
            ],
            arguments: ["-swift-version", "5", "-Onone", "-target", "arm64-apple-macosx15.0"]
        )
        let store = try Self.typeDefinition(named: "Store", in: try await Self.indexedDefinitions(of: library))

        let computed = store.variables.filter { $0.name == "cache" }.map { $0.node.print(using: .default) }
        #expect(computed.count == 1 && computed.first?.contains("Swift.String") == true, "\(computed)")
        let field = try #require(store.fields.first { $0.name == "cache" })
        let accessors = field.accessors.map { $0.symbol.demangledNode.print(using: .default) }
        #expect(!accessors.isEmpty && !accessors.contains { $0.contains("Swift.String") }, "\(accessors)")
    }

    /// Optimized, the stored properties are read in place and their accessors
    /// are gone, so the other file's computed ones are the only variables of
    /// the name left — and are still not the stored ones.
    @Test func aPrivateComputedPropertyIsPrintedWhenTheStoredOnesAccessorsAreGone() async throws {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "OptimizedSameNamedPrivateMemberFixture",
            language: .swift,
            sourceFiles: [
                FixtureSourceFile(name: "Anchor.swift", contents: "public final class FixtureAnchor {}"),
                FixtureSourceFile(name: "Alpha.swift", contents: """
                public final class OptimizedStore {
                    private var cache: [Int] = []
                    private var plain: [Int] = []
                    public init() {}
                    @inline(never) public func fill(_ value: Int) { cache.append(value); plain.append(value) }
                    @inline(never) public func total() -> Int { cache.count + plain.count }
                }
                """),
                FixtureSourceFile(name: "Beta.swift", contents: """
                extension OptimizedStore {
                    private var cache: String { @inline(never) get { "computed " + String(total()) } }
                    public func describeComputed() -> String { cache }
                }
                """),
            ],
            arguments: ["-swift-version", "5", "-O", "-wmo", "-target", "arm64-apple-macosx15.0"]
        )
        let indexer = try await Self.indexedDefinitions(of: library)
        let store = try Self.typeDefinition(named: "OptimizedStore", in: indexer)
        let computed = store.variables.map { $0.node.print(using: .default) }
        #expect(computed.count == 1 && computed.first?.contains("Swift.String") == true, "\(computed)")
        let field = try #require(store.fields.first { $0.name == "cache" })
        #expect(field.accessors.isEmpty, "\(field.accessors.map { $0.symbol.demangledNode.print(using: .default) })")
    }

    // MARK: - Extension variables

    /// A variable of a constrained extension goes under its OWN extension's
    /// constraints. `Slot` is declared in a constrained extension itself, so
    /// its context carries another signature, which comes first in the
    /// member's tree.
    private static let nestedExtensionSource = """
    public final class FixtureAnchor {}

    public struct Holder<Element> {
        public init() {}
    }

    extension Holder where Element: Equatable {
        public struct Slot {
            public init() {}
        }
    }

    extension Holder.Slot where Element: Comparable {
        public var comparableCount: Int { 1 }
    }
    """

    @Test func anExtensionVariableIsFiledUnderItsOwnExtensionsConstraints() async throws {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "NestedExtensionConstraintFixture",
            language: .swift,
            source: Self.nestedExtensionSource,
            arguments: ["-swift-version", "5", "-Onone", "-target", "arm64-apple-macosx15.0"]
        )
        let indexer = try await Self.indexedDefinitions(of: library)
        let extensionDefinition = try #require(indexer.typeExtensionDefinitions.values.joined().first { $0.variables.contains { $0.name == "comparableCount" } })
        let requirements = await extensionDefinition.genericSignature?.print(using: .default) ?? "none"
        #expect(requirements.contains("Swift.Comparable"), "\(requirements)")
    }
}
