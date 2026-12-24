import Foundation
import Testing
import MachOKit
import MachOFoundation
@_spi(Support) @testable import SwiftDeclaration
@_spi(Support) @testable import SwiftIndexing
@_spi(Support) import SwiftInterface
@_spi(Support) import SwiftPrinting
import SwiftObjCInterop
import Semantic
import SwiftSectionFixtureSupport

/// A stored property's `@objc`. Its accessors are entries of the class's
/// ObjC method table like any other member's — `count` and `setCount:` — but
/// a stored property prints from its field record, and the ObjC facts were
/// joined to every member except the fields: ShaderGraph's `SGInput` printed
/// `var type: SGDataType` with `-[SGInput type]` and `-[SGInput setType:]` in
/// its method table. The same gap reached three more readers of the facts:
/// the `final` recovery in a stripped image, the property the `@Observable`
/// folding prints in place of its storage, and the pairing of a Swift class
/// with its Objective-C methods.
@Suite(.serialized)
struct StoredPropertyObjCMemberTests {
    private static let moduleName = "StoredPropertyObjCMemberFixture"

    private static let source = """
    import Foundation
    import Observation

    public class StoredPropertyWidget: NSObject {
        @objc public var count: Int = 0
        @objc public let identifier: String = "widget"
        // The one selector the compiler would not derive from the name.
        @objc(customTitle) public var title: String = ""
        // No vtable entry: only the `@objc` tells it from a `final` one.
        @objc public dynamic var progress: Int = 0
        @objc public lazy var summary: String = "summary"
        @objc public weak var owner: NSObject?
        // The negative controls.
        public var swiftOnlyCount: Int = 0
        public final var finalCount: Int = 0
        // Shares its name with an `@objc` method, and is none itself.
        public final var queue: Int = 0
        @objc public func queue(for provider: Int) -> Int { provider }
        public override init() { super.init() }
    }

    @Observable public class ObservedWidget: NSObject {
        @objc public var tally: Int = 0
        public var swiftOnlyTally: Int = 0
        public override init() { super.init() }
    }
    """

    private enum Variant: CaseIterable, CustomTestStringConvertible {
        case full
        /// `strip -x`: the `To` thunk symbols are gone, as in every OS
        /// framework, and the public accessors' own symbols stay.
        case strippedLocals

        var testDescription: String {
            switch self {
            case .full: "full"
            case .strippedLocals: "stripped"
            }
        }
    }

    private static let strippedLibrary = Result { try CompiledFixtureCopies.strippedCopy(of: libraryURL()) }

    private static func libraryURL() throws -> URL {
        try FixtureCompiler.shared.dynamicLibrary(
            named: moduleName,
            language: .swift,
            source: source,
            arguments: ["-swift-version", "5", "-Onone", "-framework", "Foundation"]
        )
    }

    private func builder(_ variant: Variant, configure: (inout SwiftInterfaceBuilderConfiguration) -> Void = { _ in }) async throws -> SwiftInterfaceBuilder<MachOFile> {
        let libraryURL = switch variant {
        case .full: try Self.libraryURL()
        case .strippedLocals: try Self.strippedLibrary.get()
        }
        var configuration = SwiftInterfaceBuilderConfiguration()
        configure(&configuration)
        let builder = try SwiftInterfaceBuilder(configuration: configuration, eventHandlers: [], in: HostSlice.machOFile(at: libraryURL))
        try await builder.prepare()
        return builder
    }

    /// The lines of the class's body, trimmed.
    private func lines(ofClass className: String, in interface: String) throws -> [String] {
        let lines = interface.split(separator: "\n", omittingEmptySubsequences: false)
        let start = try #require(lines.firstIndex { $0.hasPrefix("class \(className):") }, "\(interface)")
        let end = try #require(lines[start...].firstIndex { $0 == "}" }, "\(interface)")
        return lines[start ... end].map { $0.trimmingCharacters(in: .whitespaces) }
    }

    // MARK: - The interface

    @Test func storedPropertiesPrintTheirObjCAttribute() async throws {
        let interface = try await builder(.full).printRoot().string
        let widgetLines = try lines(ofClass: "StoredPropertyWidget", in: interface)
        for declaration in [
            "@objc var count: Swift.Int",
            "@objc let identifier: Swift.String",
            "@objc(customTitle) var title: Swift.String",
            "@objc var progress: Swift.Int",
            "@objc lazy var summary: Swift.String",
            "@objc weak var owner: __C.NSObject?",
            "var swiftOnlyCount: Swift.Int",
            "final var finalCount: Swift.Int",
            "final var queue: Swift.Int",
        ] {
            #expect(widgetLines.contains(declaration), "\(declaration) not in:\n\(interface)")
        }
    }

    /// With the thunk symbols gone, the method table is the only evidence.
    /// It also keeps `@objc dynamic var progress` from reading as `final`: the
    /// property has no vtable entry, which without the `@objc` is exactly what
    /// a `final` one looks like.
    @Test func storedPropertiesKeepTheirObjCAttributeInAStrippedImage() async throws {
        let interface = try await builder(.strippedLocals).printRoot().string
        let widgetLines = try lines(ofClass: "StoredPropertyWidget", in: interface)
        for declaration in [
            "@objc var count: Swift.Int",
            "@objc let identifier: Swift.String",
            "@objc var progress: Swift.Int",
            // Nothing ties `customTitle` to `title` once the thunk is
            // anonymous, so nothing is claimed.
            "var title: Swift.String",
            "var swiftOnlyCount: Swift.Int",
            "final var finalCount: Swift.Int",
        ] {
            #expect(widgetLines.contains(declaration), "\(declaration) not in:\n\(interface)")
        }
    }

    /// The property the `@Observable` folding prints in place of its storage
    /// takes the attribute from the computed property the macro generated.
    @Test func aFoldedObservableStoredPropertyPrintsItsObjCAttribute() async throws {
        let folded = try await builder(.full).printRoot().string
        let foldedLines = try lines(ofClass: "ObservedWidget", in: folded)
        #expect(foldedLines.contains("@objc var tally: Swift.Int"), "\(folded)")
        #expect(foldedLines.contains("var swiftOnlyTally: Swift.Int"), "\(folded)")

        let expanded = try await builder(.full) { $0.printConfiguration.expandsMacros = true }.printRoot().string
        let expandedLines = try lines(ofClass: "ObservedWidget", in: expanded)
        #expect(expandedLines.contains("@objc var tally: Swift.Int {"), "\(expanded)")
    }

    // MARK: - The class as Objective-C sees it

    /// A Swift class printed for its Objective-C record is followed by the
    /// methods no Swift member answers to. A stored property answers to its
    /// accessors'.
    @Test(arguments: Variant.allCases)
    private func storedPropertiesAnswerTheirObjCMethods(variant: Variant) async throws {
        let builder = try await builder(variant)
        let runtimeName = try #require(builder.indexer.objcImportedClassRuntimeNames.first { $0.hasSuffix("StoredPropertyWidget") })
        let definition = try #require(builder.indexer.objcImportedClassDefinition(named: runtimeName))
        let printed = try await builder.printer.printObjCImportedClassDefinition(definition).string
        let unansweredLines = printed.components(separatedBy: "no member of the Swift class answers to").dropFirst().joined()
        for propertyName in ["count", "identifier", "progress", "summary", "owner"] {
            #expect(!unansweredLines.contains(" \(propertyName):"), "\(printed)")
        }
        if variant == .full {
            #expect(unansweredLines.isEmpty, "\(printed)")
        }
    }
}
