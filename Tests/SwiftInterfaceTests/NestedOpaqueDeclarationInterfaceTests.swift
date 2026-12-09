import Foundation
import Testing
import MachOKit
import MachOFoundation
import MachOSwiftSection
import SwiftDeclarationRendering
import SwiftInterface
import struct Semantic.SemanticString
import Demangling
import SwiftSectionTestingSupport

/// The interface of a probe that links SwiftUI alone and presents a popover:
/// `popover(isPresented:attachmentAnchor:arrowEdge:content:)`'s underlying
/// type is an opaque type of `popoverCore(…)`, which the expansion names by
/// its declaration and looks up by that name, while the outer opaque type
/// binds the probe's content view to the depth-1 parameter.
///
/// Measured before the substitution kept to type arguments (release CLI on
/// `next` at 9ac5f8da, macOS 27.2): the Body of Luma, VMPal and Keyboard
/// Cowboy views stopped at
/// `@_opaqueReturnTypeOf("$s7SwiftUI4ViewPAAE11popoverCore…Sb4Luma022CustomInstrumentRename…", 0)`
/// — `popoverCore`'s own `qd__` replaced by the app's content view, a
/// declaration no image exports, which is why the lookup failed.
@Suite(.serialized, .enabled(if: FullDyldCache.cachedHost != nil, "needs the host's dyld shared cache, where SwiftUI and SwiftUICore live"))
struct NestedOpaqueDeclarationInterfaceTests {
    private static let moduleName = "PopoverScopeProbe"

    private static let source = """
    import SwiftUI

    public struct PopoverContentView: View {
        public init() {}
        public var body: some View {
            Text("content")
        }
    }

    public struct PopoverHostView: View {
        @State private var isPresented = false
        public init() {}
        public var body: some View {
            Text("host").popover(isPresented: $isPresented) {
                PopoverContentView()
            }
        }
    }
    """

    private func printInterface() async throws -> String {
        let libraryURL = try FixtureCompiler.shared.dynamicLibrary(
            named: Self.moduleName,
            language: .swift,
            source: Self.source,
            arguments: ["-O", "-target", "arm64-apple-macosx15.0"]
        )
        let machOFile = try HostSlice.machOFile(at: libraryURL)
        let builder = try SwiftInterfaceBuilder(configuration: .init(), eventHandlers: [], in: machOFile)
        builder.addExtraDataProvider(SwiftInterfaceBuilderOpaqueTypeProvider(machO: machOFile))
        try await builder.prepare()
        return try await builder.printRoot().string
    }

    /// The `typealias Body = …` line of `viewName`'s `View` conformance.
    private func bodyLine(of viewName: String, in interface: String) throws -> String {
        let lines = interface.components(separatedBy: "\n")
        let extensionIndex = try #require(lines.firstIndex { $0.hasPrefix("extension \(Self.moduleName).\(viewName): SwiftUI.View") }, "no View conformance of \(viewName) in:\n\(interface)")
        let typealiasIndex = try #require(lines[extensionIndex...].firstIndex { $0.hasPrefix("    typealias Body = ") }, "no Body in \(viewName)'s conformance:\n\(interface)")
        return lines[typealiasIndex]
    }

    /// The mangled declarations an `@_opaqueReturnTypeOf("…", N)` in `text`
    /// names.
    private func opaqueDeclarationNames(in text: String) -> [String] {
        let marker = "@_opaqueReturnTypeOf(\""
        var names: [String] = []
        var remainder = Substring(text)
        while let markerRange = remainder.range(of: marker) {
            let afterMarker = remainder[markerRange.upperBound...]
            guard let closingQuote = afterMarker.firstIndex(of: "\"") else { break }
            names.append(String(afterMarker[..<closingQuote]))
            remainder = afterMarker[closingQuote...]
        }
        return names
    }

    @Test func popoverBodyExpandsWithItsContentViewAsAnArgument() async throws {
        let interface = try await printInterface()
        let body = try bodyLine(of: "PopoverHostView", in: interface)

        // A SwiftUI declaration cannot mention the probe: if one does, a
        // substitution reached into the declaration. Read demangled: the
        // mangling spells the module name with word substitutions
        // (`0O10ScopeProbe` reuses `Popover`), so a text search for it misses.
        for declarationName in opaqueDeclarationNames(in: body) {
            let declarationNode = try demangleAsNodeTransient(declarationName)
            let declarationText = await declarationNode.print(using: DemangleOptions.default)
            #expect(!declarationText.contains(Self.moduleName), "a SwiftUI declaration was rewritten with the probe's types: \(declarationText)")
        }
        #expect(!body.contains("@_opaqueReturnTypeOf("), "\(body)")
        #expect(body.contains("\(Self.moduleName).PopoverContentView"), "\(body)")
    }
}
