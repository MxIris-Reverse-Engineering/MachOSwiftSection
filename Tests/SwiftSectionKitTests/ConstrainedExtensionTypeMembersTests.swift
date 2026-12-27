import Foundation
import Testing
import SwiftSectionFixtureSupport
import SwiftSectionKit

/// A type declared in a constrained extension keeps its members (evolution
/// proposal `members-of-types-in-constrained-extensions`).
///
/// Its descriptor and its symbols spell the extension differently, and the
/// index compared the two as they stood: the type matched none of its symbols
/// and printed with its stored properties alone, in `dump` and `interface`
/// alike. Foundation's `Measurement.FormatStyle.ByteCount` lost its public
/// initializer and `format(_:)` that way.
@Suite(.serialized)
struct ConstrainedExtensionTypeMembersTests {
    // MARK: - Every way the two spell the extension

    /// One type per way the spellings differ, an enum and a class among them.
    /// `present()` and `label` of each are what went missing.
    private static let spellingsSource = """
    import ObjectiveC

    public final class FixtureAnchor {}

    public protocol Marker { associatedtype Payload }
    public protocol Refined: Marker {}
    public protocol Holding { associatedtype Item; associatedtype Rest: Holding }

    public struct Free<Value> { public init() {} }
    public struct Bounded<Value: Marker> { public init() {} }
    public struct Pair<First, Second> { public init() {} }
    public struct Tied<Element: Equatable, Other> { public init() {} }
    public struct Owner<Value: ~Copyable>: ~Copyable { public init() {} }
    public struct Outer<Value> { public struct Middle {} }
    extension Array { public struct Segment {} }
    extension Optional { public struct Segment {} }

    // The symbol writes the whole signature, its parameter count included.
    extension Free where Value: Marker {
        public struct WholeSignature { public init() {}; public func present() {}; public var label: Int { 1 } }
    }
    // The symbol writes only what the extension adds.
    extension Bounded where Value: Equatable {
        public enum Shortened { case only; public init() { self = .only }; public func present() {}; public var label: Int { 1 } }
    }
    // The descriptor does not record a marker protocol.
    extension Free where Value: Sendable {
        public class MarkerProtocol { public init() {}; public func present() {}; public var label: Int { 1 }; public final var fixed = 1; public var moving = 1 }
    }
    // Likewise, with a same-type requirement added.
    extension Tied where Other == Int {
        public struct SameType { public init() {}; public func present() {}; public var label: Int { 1 } }
    }
    // The extended type is nested, and the descriptor binds the arguments of
    // the type around it.
    extension Outer.Middle where Value == Int {
        public struct BoundOutside { public init() {}; public func present() {}; public var label: Int { 1 } }
    }
    // The same around a type printed as sugar, `[A].Segment.UnderSugar`: not
    // even the printed names agree.
    extension Array.Segment where Element: Marker {
        public struct UnderSugar { public init() {}; public func present() {}; public var label: Int { 1 } }
    }
    extension Optional.Segment where Wrapped: Marker {
        public struct UnderOptional { public init() {}; public func present() {}; public var label: Int { 1 } }
    }
    // The descriptor names the protocol of an associated type.
    extension Tied where Other: Holding, Other.Item: Hashable, Other.Rest.Item == Int {
        public struct Associated { public init() {}; public func present() {}; public var label: Int { 1 } }
    }
    // The symbol has an extension, the descriptor the type itself.
    extension Owner where Value: ~Copyable {
        public struct InSymbolExtension { public init() {}; public func present() {}; public var label: Int { 1 } }
    }
    // The descriptor has an extension, the symbol the type itself.
    extension Owner {
        public struct InDescriptorExtension { public init() {}; public func present() {}; public var label: Int { 1 } }
    }
    // Both spell these two alike. `interface` had their members all along,
    // `dump` looked them up under a name with the signature in it.
    extension Bounded where Value: Refined {
        public struct Implied { public init() {}; public func present() {}; public var label: Int { 1 } }
    }
    extension Pair where First: Marker {
        public struct TwoParameters { public init() {}; public func present() {}; public var label: Int { 1 } }
    }
    // No constraint at all; `dump` looked it up without the module `__C`.
    extension NSObject {
        public struct InImportedClass { public init() {}; public func present() {}; public var label: Int { 1 } }
    }
    """

    private static let spelledTypeNames = [
        "WholeSignature", "Shortened", "MarkerProtocol", "SameType", "Associated",
        "BoundOutside", "UnderSugar", "UnderOptional",
        "InSymbolExtension", "InDescriptorExtension", "Implied", "TwoParameters", "InImportedClass",
    ]

    private static func source(named moduleName: String, files: [FixtureSourceFile], arguments: [String]) throws -> MachOSource {
        let libraryURL = try FixtureCompiler.shared.dynamicLibrary(
            named: moduleName,
            language: .swift,
            sourceFiles: files,
            arguments: ["-swift-version", "5", "-target", "arm64-apple-macosx15.0"] + arguments
        )
        return .file(path: libraryURL.path, architecture: nil)
    }

    private static func interface(of source: MachOSource) async throws -> String {
        let output = RecordingOutput()
        try await InterfaceRequest(source: source).run(output: output, environment: .testing)
        return output.printedProduct
    }

    private static func dump(of source: MachOSource) async throws -> String {
        let output = RecordingOutput()
        try await DumpRequest(source: source).run(output: output, environment: .testing)
        return output.printedProduct
    }

    /// The bodies of every declaration whose header line ends in `name`, or in
    /// `name` and what it inherits from: the lines between that line and the
    /// closing brace at its indentation. A declaration printed `{}` has an
    /// empty body.
    private static func bodies(ofTypeNamed name: String, in print: String) -> [String] {
        let lines = print.split(separator: "\n", omittingEmptySubsequences: false)
        var bodies: [String] = []
        for (lineIndex, line) in lines.enumerated() {
            let words = line.split(separator: " ")
            guard let keywordIndex = words.firstIndex(where: { ["struct", "enum", "class", "actor"].contains($0) }),
                  !words[..<keywordIndex].contains("extension"),
                  let declaredName = words.dropFirst(keywordIndex + 1).first(where: { word in
                      word.split(whereSeparator: { ".:<>".contains($0) }).last.map(String.init) == name
                  }), !declaredName.isEmpty
            else { continue }
            if line.hasSuffix("{}") {
                bodies.append("")
                continue
            }
            guard line.hasSuffix("{") else { continue }
            let closingLine = line.prefix { $0 == " " } + "}"
            let bodyLines = lines[(lineIndex + 1)...].prefix { $0 != closingLine }
            bodies.append(bodyLines.joined(separator: "\n"))
        }
        return bodies
    }

    private static func body(ofTypeNamed name: String, in print: String, sourceLocation: SourceLocation = #_sourceLocation) throws -> String {
        let bodies = bodies(ofTypeNamed: name, in: print)
        try #require(bodies.count == 1, "\(bodies.count) declarations of \(name) in:\n\(print)", sourceLocation: sourceLocation)
        return bodies[0]
    }

    private static func spellingsLibrary() throws -> MachOSource {
        try source(
            named: "ConstrainedExtensionSpellings",
            files: [FixtureSourceFile(name: "Spellings.swift", contents: spellingsSource)],
            arguments: ["-Onone"]
        )
    }

    @Test func theInterfacePrintsTheMembersOfATypeInAConstrainedExtension() async throws {
        let interface = try await Self.interface(of: try Self.spellingsLibrary())
        for typeName in Self.spelledTypeNames {
            let body = try Self.body(ofTypeNamed: typeName, in: interface)
            #expect(body.contains("init()"), "\(typeName) has no initializer:\n\(body)")
            #expect(body.contains("func present()"), "\(typeName) has no method:\n\(body)")
            #expect(body.contains("var label: Swift.Int {"), "\(typeName) has no computed property:\n\(body)")
        }
    }

    @Test func theDumpListsTheMembersOfATypeInAConstrainedExtension() async throws {
        let dump = try await Self.dump(of: try Self.spellingsLibrary())
        for typeName in Self.spelledTypeNames {
            let body = try Self.body(ofTypeNamed: typeName, in: dump)
            #expect(body.contains(".init() -> "), "\(typeName) has no initializer:\n\(body)")
            #expect(body.contains(".present() -> ()"), "\(typeName) has no method:\n\(body)")
            #expect(body.contains(".label.getter : Swift.Int"), "\(typeName) has no computed property:\n\(body)")
        }
    }

    /// Which stored properties of a class are `final` is read off the accessors
    /// its vtable has, looked up under the same name as its members.
    @Test func theDumpTellsWhichStoredPropertiesAreFinal() async throws {
        let body = try Self.body(ofTypeNamed: "MarkerProtocol", in: try await Self.dump(of: try Self.spellingsLibrary()))
        #expect(body.contains("final var fixed: Swift.Int"), "\(body)")
        #expect(body.contains("var moving: Swift.Int") && !body.contains("final var moving"), "\(body)")
    }

    // MARK: - Same-named private types

    /// Two files declare a private `Helper` each, in extensions constrained
    /// alike: the printed name and the signature agree, the discriminator does
    /// not.
    @Test func sameNamedPrivateTypesKeepTheirOwnMembers() async throws {
        let library = try Self.source(
            named: "ConstrainedExtensionPrivateTypes",
            files: [
                FixtureSourceFile(name: "Shared.swift", contents: """
                public final class FixtureAnchor {}
                public protocol Marker {}
                public struct Free<Value> { public init() {} }
                """),
                FixtureSourceFile(name: "First.swift", contents: """
                extension Free where Value: Marker {
                    private struct Helper { func first() {} }
                    public func useFirst() { Helper().first() }
                }
                """),
                FixtureSourceFile(name: "Second.swift", contents: """
                extension Free where Value: Marker {
                    private struct Helper { func second() {} }
                    public func useSecond() { Helper().second() }
                }
                """),
            ],
            arguments: ["-Onone"]
        )
        let bodies = Self.bodies(ofTypeNamed: "Helper", in: try await Self.interface(of: library))
        #expect(bodies.count == 2, "\(bodies)")
        #expect(bodies.count { $0.contains("func first()") && !$0.contains("func second()") } == 1, "\(bodies)")
        #expect(bodies.count { $0.contains("func second()") && !$0.contains("func first()") } == 1, "\(bodies)")
    }

    // MARK: - What else is read off the type's name

    private static let classesSource = """
    import Distributed
    import Observation

    public final class FixtureAnchor {}
    public protocol Marker {}
    public struct Free<Value> { public init() {} }

    extension Free where Value: Marker {
        open class Base {
            public init() {}
            open func work() {}
            open var state: Int { 0 }
        }
        open class Derived: Base {
            open override func work() {}
            open override var state: Int { 1 }
            open func own() {}
        }
        @Observable public final class Model {
            @ObservationIgnored private var _cache: [Int] = []
            public var count = 0
            public init() {}
        }
        public struct Entry: Equatable {
            public var position: Int
            public static func == (left: Entry, right: Entry) -> Bool { left.position == right.position }
            public static func == (left: Entry, right: Int) -> Bool { left.position == right }
        }
    }

    // Named `[A].Segment.…` by their descriptors.
    extension Array { public struct Segment {} }
    open class PlainBase {
        public init() {}
        open func work() {}
    }
    extension Array.Segment where Element: Marker {
        open class DerivedUnderSugar: PlainBase {
            open override func work() {}
        }
        public distributed actor Speaker {
            public typealias ActorSystem = LocalTestingDistributedActorSystem
            public distributed func speak() async throws {}
        }
    }
    """

    private static func classesLibrary(arguments: [String]) throws -> MachOSource {
        try source(
            named: "ConstrainedExtensionClasses",
            files: [FixtureSourceFile(name: "Classes.swift", contents: classesSource)],
            arguments: arguments
        )
    }

    private static func classesInterface(arguments: [String]) async throws -> String {
        try await interface(of: classesLibrary(arguments: arguments))
    }

    /// `dump` names an override's slot by the symbol at its implementation, and
    /// prints the address where it finds none.
    @Test(arguments: ["Derived", "DerivedUnderSugar"])
    func theDumpNamesAnOverridingMember(typeName: String) async throws {
        let body = try Self.body(ofTypeNamed: typeName, in: try await Self.dump(of: try Self.classesLibrary(arguments: ["-Onone"])))
        #expect(body.split(separator: "\n").contains { $0.contains("override") && $0.contains(".\(typeName).work() -> ()") }, "\(body)")
        #expect(!body.contains("sub_"), "\(body)")
    }

    @Test func aDistributedActorSaysSo() async throws {
        let library = try Self.classesLibrary(arguments: ["-Onone"])
        let interface = try await Self.interface(of: library)
        #expect(interface.contains("distributed actor Speaker {"), "\(interface)")
        let dump = try await Self.dump(of: library)
        #expect(dump.split(separator: "\n").contains { $0.hasPrefix("distributed actor ") && $0.contains(".Speaker {") }, "\(dump)")
        #expect(try Self.body(ofTypeNamed: "Speaker", in: dump).contains("distributed func"), "\(dump)")
    }

    @Test(arguments: ["-Onone", "-O"])
    func aMemberOverridingTheSuperclassSaysSo(optimization: String) async throws {
        let interface = try await Self.classesInterface(arguments: [optimization])
        let derived = try Self.body(ofTypeNamed: "Derived", in: interface)
        #expect(derived.contains("override func work()"), "\(derived)")
        #expect(derived.contains("override var state: Swift.Int"), "\(derived)")
        #expect(derived.contains("func own()"), "\(derived)")
        #expect(!derived.contains("override func own()"), "\(derived)")
    }

    /// `_cache` is the source's own: the initial value is written on it. An
    /// optimized image keeps that expression and none of its accessors, so the
    /// expression's context is all there is to go by; unread, `_cache` passed
    /// for the storage of a tracked `cache`.
    @Test(arguments: ["-Onone", "-O"])
    func anObservableClassFoldsToItsSource(optimization: String) async throws {
        let interface = try await Self.classesInterface(arguments: [optimization])
        let model = try Self.body(ofTypeNamed: "Model", in: interface)
        #expect(model.contains("var _cache: [Swift.Int]"), "\(model)")
        #expect(!model.contains("var cache"), "\(model)")
        #expect(model.contains("var count: Swift.Int"), "\(model)")
        for generated in ["_count", "_$observationRegistrar", "func access", "func withMutation"] {
            #expect(!model.contains(generated), "\(generated) in:\n\(model)")
        }
    }

    /// The `==` the conformance requires is printed in its extension, and only
    /// there; the overload beside it is no witness and stays in the type.
    @Test func theEqualityWitnessLeavesTheBody() async throws {
        let interface = try await Self.classesInterface(arguments: ["-Onone"])
        let entry = try Self.body(ofTypeNamed: "Entry", in: interface)
        let operators = entry.split(separator: "\n").filter { $0.contains("static func ==") }
        #expect(operators.count == 1 && operators.first?.contains(", _: Swift.Int) -> Swift.Bool") == true, "\(entry)")
        #expect(interface.contains("Free.Entry: Swift.Equatable {"), "\(interface)")
    }
}
