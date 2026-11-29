import Foundation
import Testing
import MachOKit
import SwiftSectionFixtureSupport
@testable import CrossReferenceAnalysis

/// A type instantiated from its mangled name, read from a standalone file.
///
/// The set of files holds no libswiftCore, so the image's
/// `__swift_instantiateConcreteTypeFromMangledName` helper reaches the
/// runtime's `swift_getTypeByMangledNameInContext…` through a stub that
/// resolves to an imported symbol, not to a function. The scan recognized
/// such a helper by its name or, stripped of that name, by calling a function
/// it knew to be the runtime's — never by the imported symbol. So in a
/// stripped file, the shape the scan exists for, every instantiation went
/// unreported, and `refs --type` answered nothing (2026-11-29 codebase
/// audit, finding 3).
@Suite
struct StrippedStandaloneInstantiationTests {
    private static let moduleName = "StrippedStandaloneInstantiationFixture"

    /// `FixtureAnchor` is ballast: a fixture dylib with no class has no
    /// `__DATA` segment, which older MachOKit releases mis-walked. Each
    /// function instantiates a standard library generic from its mangled
    /// name.
    private static let source = """
    public final class FixtureAnchor {}

    @inline(never) public func arrayOfStringsType() -> Any.Type { [String].self }
    @inline(never) public func dictionaryType() -> Any.Type { [String: Int].self }
    """

    private func compiledLibrary() throws -> URL {
        try FixtureCompiler.shared.dynamicLibrary(
            named: Self.moduleName,
            language: .swift,
            source: Self.source,
            arguments: ["-swift-version", "5", "-O", "-target", "arm64-apple-macosx15.0"]
        )
    }

    /// The mangled names the file's functions instantiate, in scan order.
    private func instantiatedNames(inFileAt url: URL) throws -> [SwiftTypeName] {
        let analyzer = try CrossReferenceAnalyzer(machOFiles: [try MachOFile(url: url)])
        return analyzer.referenceTable(ofImageAt: 0).references.compactMap { reference in
            guard case .swiftTypeName(let name) = reference.target, case .mangledName = name else { return nil }
            return name
        }
    }

    @Test func aStrippedFileStillInstantiatesItsTypesFromMangledNames() throws {
        let library = try compiledLibrary()
        let unstripped = try instantiatedNames(inFileAt: library)
        try #require(unstripped.count >= 2, "the fixture instantiates \(unstripped.count) types from mangled names")
        // Without its local symbols, the helper's name among them.
        let stripped = try instantiatedNames(inFileAt: try CompiledFixtureCopies.strippedCopy(of: library))
        #expect(stripped == unstripped)
    }
}
