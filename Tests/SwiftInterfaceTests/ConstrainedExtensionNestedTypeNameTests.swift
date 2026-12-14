import Foundation
import Testing
import MachOKit
import MachOFoundation
import MachOSwiftSection
@_spi(Support) @testable import SwiftInterface
import Semantic
import SwiftSectionTestingSupport

/// A type declared in a constrained extension of a generic type is parented on
/// an extension context whose descriptor holds the extension's requirements.
/// `SymbolicDemangler` builds that context's generic signature from the
/// requirements alone, without a parameter count, and the interface printer
/// left the signature in while hiding its where clause — so the name printed
/// as `Swift.Optional<>.Child`, and so did the headers of the type's
/// conformance extensions (SwiftUI: `extension Swift.Optional<>.ChildTableColumn:
/// AttributeGraph._AttributeBody {}`). Under `removeBoundGeneric` the printer
/// now leaves an extension context's signature out, and the name is
/// `Swift.Optional.Child`.
@Suite(.serialized)
struct ConstrainedExtensionNestedTypeNameTests {
    /// `FixtureAnchor` is ballast: a struct-only fixture dylib has no `__DATA`
    /// segment and MachOKit before 0.52.103 mis-walked its chained-fixup pages.
    /// The conformances to `Labeled` give each nested type an extension of its
    /// own, headed with its name.
    private static let source = """
    public final class FixtureAnchor {}

    public protocol Content {}

    public protocol Labeled {
        var label: String { get }
    }

    extension Optional where Wrapped: Content {
        public struct Child: Labeled {
            public var label: String { "child" }
        }
    }

    public struct Container<Element> {
        public init() {}
    }

    extension Container where Element: Content {
        public struct Nested: Labeled {
            public var label: String { "nested" }
        }
    }
    """

    private func renderInterface() async throws -> String {
        let libraryURL = try FixtureCompiler.shared.dynamicLibrary(
            named: "ProbeConstrainedExtensionNestedType",
            language: .swift,
            sourceFiles: [FixtureSourceFile(name: "ConstrainedExtensions.swift", contents: Self.source)],
            arguments: ["-O", "-enable-library-evolution", "-target", "arm64-apple-macosx15.0"]
        )
        let machOFile = try HostSlice.machOFile(at: libraryURL)
        let builder = try SwiftInterfaceBuilder(configuration: .init(), eventHandlers: [], in: machOFile)
        try await builder.prepare()
        return try await builder.printRoot().string
    }

    /// Whether a top-level `extension` header ends with `headerSuffix`.
    private func containsExtensionHeader(endingWith headerSuffix: String, in interface: String) -> Bool {
        interface.split(separator: "\n").contains { line in
            line.hasPrefix("extension ") && (line.hasSuffix(headerSuffix + " {") || line.hasSuffix(headerSuffix + " {}"))
        }
    }

    @Test("a type in a constrained extension is named without empty generic brackets")
    func typeInConstrainedExtensionIsNamedWithoutEmptyBrackets() async throws {
        let interface = try await renderInterface()

        #expect(!interface.contains("<>"), "\(interface)")
        #expect(containsExtensionHeader(endingWith: "Swift.Optional.Child: ProbeConstrainedExtensionNestedType.Labeled", in: interface), "\(interface)")
        #expect(containsExtensionHeader(endingWith: "ProbeConstrainedExtensionNestedType.Container.Nested: ProbeConstrainedExtensionNestedType.Labeled", in: interface), "\(interface)")
    }
}
