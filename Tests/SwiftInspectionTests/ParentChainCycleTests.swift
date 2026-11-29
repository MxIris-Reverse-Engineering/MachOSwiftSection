import Foundation
import Testing
import MachOKit
import MachOFoundation
@testable import MachOSwiftSection
@_spi(Internals) @testable import SwiftInspection
import SwiftSectionFixtureSupport

/// A context descriptor whose parent pointer leads back to itself, which
/// only a malformed binary has. Every walk up the parents followed it for
/// ever: the generic context read each generic parent's own context, which
/// walked its parents in turn, until the stack ran out; the module lookup
/// and the depth layout spun (2026-11-29 codebase audit, finding 6). In a
/// child process, where they used to crash or hang.
@Suite
struct ParentChainCycleTests {
    private static let moduleName = "ParentChainCycleFixture"

    /// `FixtureAnchor` is ballast: a fixture dylib with no class has no
    /// `__DATA` segment, which older MachOKit releases mis-walked.
    private static let source = """
    public final class FixtureAnchor {}

    public struct Box<Value> {
        public var value: Value
    }

    public struct Pair<First, Second> {
        public var first: First
        public var second: Second
    }
    """

    private static func typeDescriptor(named name: String, in machOFile: MachOFile) throws -> TypeContextDescriptorWrapper {
        try #require(try machOFile.swift.typeContextDescriptors.first { try $0.namedContextDescriptor.name(in: machOFile.context) == name }, "no \(name) in the fixture")
    }

    @Test func aGenericTypeThatIsItsOwnParentReadsAsUnreadable() async {
        await #expect(processExitsWith: .success) {
            exit(Self.readTheTypeThatIsItsOwnParent())
        }
    }

    private static func readTheTypeThatIsItsOwnParent() -> Int32 {
        do {
            let library = try FixtureCompiler.shared.dynamicLibrary(
                named: moduleName,
                language: .swift,
                source: source,
                arguments: ["-swift-version", "5", "-Onone", "-target", "arm64-apple-macosx15.0"]
            )
            // A context descriptor's parent pointer sits at offset 4, after
            // its flags; -4 leads back to the descriptor itself.
            let patchedLibrary = try CompiledFixtureCopies.patchedCopy(of: library) { bytes, file in
                let box = try typeDescriptor(named: "Box", in: file).typeContextDescriptor.offset
                CompiledFixtureCopies.write(Int32(-4), at: box + 4, in: &bytes)
            }
            let patched = try HostSlice.machOFile(at: patchedLibrary)
            let box = try typeDescriptor(named: "Box", in: patched).typeContextDescriptor
            let genericContextIsUnreadable = (try? box.genericContext(in: patched.context)) == nil
            let moduleIsUnreadable = (try? box.moduleContextDescriptor(in: patched.context)) == nil
            // An intact generic context, laid out against the chain that
            // leads back into itself.
            let pair = try typeDescriptor(named: "Pair", in: patched).typeContextDescriptor
            guard let pairContext = try pair.genericContext(in: patched.context) else { return EXIT_FAILURE }
            _ = GenericParameterDepthLayout.make(for: pairContext, ownedBy: box, in: patched.context)
            return genericContextIsUnreadable && moduleIsUnreadable ? EXIT_SUCCESS : 2
        } catch {
            return EXIT_FAILURE
        }
    }
}
