import Foundation
import Testing
import MachOKit
import MachOFoundation
import MachOSwiftSection
import SwiftDeclarationRendering
import SwiftInterface
import struct Semantic.SemanticString
import SwiftSectionTestingSupport

/// The interface of a probe whose accessor thunks the machine outliner split
/// up (`-Osize`): each `Body` prints as the type its satisfied branch names,
/// under the comment listing both branches with their versions.
///
/// The probe is `OutlinedAccessorThunkFixtureTests`' (SwiftThunkAnalysisTests),
/// in the same two files: inside the file declaring `probeGlass()` the
/// compiler would write its underlying type into `OpaqueArmsView.body`'s
/// descriptor, and the `Body` would no longer pass through `probeGlass()`'s
/// opaque type.
///
/// Measured before the outlined-accessor-thunks proposal (release CLI on
/// `next` at bd1bf034, macOS 27.2): both `Body` lines printed
/// `typealias Body = accessor function at N`, with no comment.
@Suite(.serialized, .enabled(if: FullDyldCache.cachedHost != nil, "needs the host's dyld shared cache, where SwiftUI and SwiftUICore live"))
struct OutlinedAccessorThunkInterfaceTests {
    private static let declarationSource = """
    import SwiftUI

    extension View {
        public func probeGlass() -> some View {
            if #available(macOS 26.0, *) {
                return self.glassEffect()
            } else {
                return self.background(.ultraThinMaterial)
            }
        }
    }
    """

    private static let viewSource = """
    import SwiftUI

    public struct OpaqueArmsView: View {
        public init() {}
        public var body: some View {
            Text("opaque arms").probeGlass()
        }
    }

    public struct TaskArmsView: View {
        public init() {}
        public var body: some View {
            Text("task arms").task {}
        }
    }
    """

    private static let commentHeading = "    // Body is picked at run time by an availability check (SE-0360):"

    private func printInterface() async throws -> String {
        let libraryURL = try FixtureCompiler.shared.dynamicLibrary(
            named: "OutlinedProbe",
            language: .swift,
            sourceFiles: [
                FixtureSourceFile(name: "Declarations.swift", contents: Self.declarationSource),
                FixtureSourceFile(name: "Views.swift", contents: Self.viewSource),
            ],
            arguments: ["-Osize", "-target", "arm64-apple-macosx15.0"]
        )
        let machOFile = try HostSlice.machOFile(at: libraryURL)
        let builder = try SwiftInterfaceBuilder(configuration: .init(), eventHandlers: [], in: machOFile)
        // The witnesses are opaque types: read through their accessor thunks.
        builder.addExtraDataProvider(SwiftInterfaceBuilderOpaqueTypeProvider(machO: machOFile))
        try await builder.prepare()
        return try await builder.printRoot().string
    }

    /// The comment and `typealias` lines printed for `viewName`'s `Body`:
    /// the four lines ending at the `typealias`.
    private func bodyLines(of viewName: String, in interface: String) throws -> [String] {
        let lines = interface.components(separatedBy: "\n")
        let extensionIndex = try #require(lines.firstIndex { $0.hasPrefix("extension OutlinedProbe.\(viewName): SwiftUI.View") }, "no View conformance of \(viewName) in:\n\(interface)")
        let typealiasIndex = try #require(lines[extensionIndex...].firstIndex { $0.hasPrefix("    typealias Body = ") }, "no Body in \(viewName)'s conformance:\n\(interface)")
        try #require(typealiasIndex - extensionIndex >= 4, "no comment above \(viewName).Body:\n\(lines[extensionIndex ... typealiasIndex].joined(separator: "\n"))")
        return Array(lines[(typealiasIndex - 3) ... typealiasIndex])
    }

    @Test func probeInterfacePrintsTheBodyWithItsBranchComment() async throws {
        let interface = try await printInterface()
        #expect(!interface.contains("accessor function at"), "\(interface)")

        #expect(try bodyLines(of: "TaskArmsView", in: interface) == [
            Self.commentHeading,
            "    //   macOS 26.4 or later: SwiftUI.ModifiedContent<SwiftUI.Text, SwiftUI._TaskModifier2>",
            "    //   before macOS 26.4:   SwiftUI.ModifiedContent<SwiftUI.Text, SwiftUI._TaskModifier>",
            "    typealias Body = SwiftUI.ModifiedContent<SwiftUI.Text, SwiftUI._TaskModifier2>",
        ])

        // `glassEffect()` expands to the host SwiftUICore's implementation
        // (`StaticIf<GlassEnabledPredicate, GlassEffectModifier, EmptyModifier>`
        // on macOS 27.2) and `background(_:)`'s modifier is the host's too;
        // the probe decides the modified view and which branch is which.
        let opaqueArmsLines = try bodyLines(of: "OpaqueArmsView", in: interface)
        #expect(opaqueArmsLines[0] == Self.commentHeading, "\(opaqueArmsLines)")
        let satisfiedPrefix = "    //   macOS 26.0 or later: "
        let notSatisfiedPrefix = "    //   before macOS 26.0:   "
        let typealiasPrefix = "    typealias Body = "
        try #require(opaqueArmsLines[1].hasPrefix(satisfiedPrefix), "\(opaqueArmsLines)")
        try #require(opaqueArmsLines[2].hasPrefix(notSatisfiedPrefix), "\(opaqueArmsLines)")
        let satisfiedType = String(opaqueArmsLines[1].dropFirst(satisfiedPrefix.count))
        let notSatisfiedType = String(opaqueArmsLines[2].dropFirst(notSatisfiedPrefix.count))
        #expect(satisfiedType.hasPrefix("SwiftUI.ModifiedContent<SwiftUI.Text, "), "\(satisfiedType)")
        #expect(satisfiedType.contains("Glass"), "\(satisfiedType)")
        #expect(notSatisfiedType.hasPrefix("SwiftUI.ModifiedContent<SwiftUI.Text, "), "\(notSatisfiedType)")
        #expect(notSatisfiedType.contains("SwiftUI.Material"), "\(notSatisfiedType)")
        #expect(opaqueArmsLines[3] == typealiasPrefix + satisfiedType, "\(opaqueArmsLines)")
    }
}
