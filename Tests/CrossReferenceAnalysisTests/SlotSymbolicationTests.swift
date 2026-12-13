import Foundation
import Testing
import MachOKit
import SwiftSectionFixtureSupport
@_spi(Internals) import MachOCodeReferences
@testable import CrossReferenceAnalysis
import CrossReferenceTestingSupport

/// What a pointer slot holds, in libraries compiled for the test and loaded
/// into the process (2026-11-29 codebase audit, findings 4 and 11).
@Suite(.enabled(if: SharedAnalyzer.analyzer != nil, "needs an arm64 process with a dyld shared cache"))
struct SlotSymbolicationTests {
    /// `FixtureAnchor` is ballast: a fixture dylib with no class has no
    /// `__DATA` segment, which older MachOKit releases mis-walked. The
    /// metatype reads `Int`'s metadata through a GOT slot.
    private static let swiftSource = """
    public final class FixtureAnchor {}

    @inline(never) public func integerType() -> Any.Type { Int.self }
    """

    /// The process's analyzer, made after `library` was loaded, and the
    /// library's position in it.
    private static func analyzer(afterLoading library: URL) throws -> (analyzer: CrossReferenceAnalyzer, imageIndex: Int) {
        guard dlopen(library.path, RTLD_NOW | RTLD_LOCAL) != nil else {
            throw CompiledFixture.Failure(description: "could not load \(library.lastPathComponent): \(dlerror().map { String(cString: $0) } ?? "")")
        }
        let analyzer = try #require(CrossReferenceAnalyzer())
        let imageIndex = try #require(analyzer.imagePaths.firstIndex { $0.hasSuffix("/" + library.lastPathComponent) })
        return (analyzer, imageIndex)
    }

    /// The unslid address of the image's GOT slot holding `value`.
    private static func globalOffsetTableSlot(holding value: UInt, inImageAt imageIndex: Int, of analyzer: CrossReferenceAnalyzer) -> UInt64? {
        for section in analyzer.images[imageIndex].sections64 where section.sectionName == "__got" || section.sectionName == "__auth_got" {
            for slot in stride(from: UInt64(section.address), to: UInt64(section.address) + UInt64(section.size), by: 8) {
                let runtimeSlot = analyzer.imageSet.runtimeAddress(of: CodeLocation(imageIndex: imageIndex, address: slot))
                if analyzer.memory.pointer(at: runtimeSlot) == value { return slot }
            }
        }
        return nil
    }

    private static func runtimeAddress(ofSymbolNamed name: String) throws -> UInt {
        UInt(bitPattern: try #require(dlsym(UnsafeMutableRawPointer(bitPattern: -2), name), "no \(name) in the process"))
    }

    /// `__TEXT` holds more than code — a protocol or method descriptor, a
    /// constant — and a slot holding the address of any of it was said to
    /// lead to a function. Here a constant one library exports, which the
    /// other reads through its GOT: the slot names the constant's symbol, as
    /// a slot of any data symbol does (step 6A of
    /// `function-catalog-and-annotated-disassembly`).
    @Test func aSlotHoldingDataInTextLeadsToNoFunction() throws {
        let provider = try FixtureCompiler.shared.dynamicLibrary(
            named: "SlotSymbolicationProvider",
            language: .c,
            sourceFiles: [FixtureSourceFile(name: "Provider.c", contents: "const long slotProvidedConstant[4] = {1, 2, 3, 4};\n")],
            arguments: ["-arch", "arm64", "-O1"]
        )
        let reader = try FixtureCompiler.shared.dynamicLibrary(
            named: "SlotSymbolicationReader",
            language: .c,
            sourceFiles: [FixtureSourceFile(name: "Reader.c", contents: """
            extern const long slotProvidedConstant[4];
            long readSlotProvidedConstant(int index) { return slotProvidedConstant[index]; }
            """)],
            // The provider's install name is `@rpath/…`.
            arguments: ["-arch", "arm64", "-O1", provider.path, "-Wl,-rpath," + provider.deletingLastPathComponent().path]
        )
        let (analyzer, imageIndex) = try Self.analyzer(afterLoading: reader)
        let constant = try Self.runtimeAddress(ofSymbolNamed: "slotProvidedConstant")
        try #require(analyzer.location(ofRuntimeAddress: constant) != nil, "the constant lies in no image's __TEXT")
        let slot = try #require(Self.globalOffsetTableSlot(holding: constant, inImageAt: imageIndex, of: analyzer), "no GOT slot holds the constant")
        #expect(analyzer.symbolication(of: slot, inImageAt: imageIndex).meaning == .pointerSlot(.globalOffsetTable, target: .importedSymbol(name: "_slotProvidedConstant")))
    }

    /// A struct's metadata is the type, as the scan reads it.
    @Test func aSlotHoldingValueMetadataLeadsToItsType() throws {
        let library = try FixtureCompiler.shared.dynamicLibrary(named: "SlotSymbolicationFixture", language: .swift, source: Self.swiftSource, arguments: ["-swift-version", "5", "-O", "-target", "arm64-apple-macosx15.0"])
        let (analyzer, imageIndex) = try Self.analyzer(afterLoading: library)
        let integerMetadata = try Self.runtimeAddress(ofSymbolNamed: "$sSiN")
        let integerDescriptor = try #require(analyzer.location(ofRuntimeAddress: try Self.runtimeAddress(ofSymbolNamed: "$sSiMn")))
        let slot = try #require(Self.globalOffsetTableSlot(holding: integerMetadata, inImageAt: imageIndex, of: analyzer), "no GOT slot holds Int's metadata")
        #expect(analyzer.symbolication(of: slot, inImageAt: imageIndex).meaning == .pointerSlot(.globalOffsetTable, target: .swiftType(descriptor: integerDescriptor)))
    }

    /// A protocol reference whose value is no protocol: `protocol_t`'s name
    /// was read eight bytes past it without asking whether anything is
    /// mapped there, and the process faulted. libobjc fixes up the protocol
    /// references of an image it knows, so the slot sits in a C library
    /// with no `__objc_imageinfo`, which libobjc leaves alone. In a child
    /// process, where the read used to fault.
    @Test func aProtocolReferenceToNothingMappedReadsAsUnrecognized() async {
        await #expect(processExitsWith: .success) {
            exit(Self.symbolicateAProtocolReferenceToNothingMapped())
        }
    }

    private static func symbolicateAProtocolReferenceToNothingMapped() -> Int32 {
        do {
            let library = try CompiledFixture.load(
                named: "MalformedProtocolReference",
                sources: ["MalformedProtocolReference.c": """
                __attribute__((used, section("__DATA,__objc_protorefs"))) static void *malformedProtocolReference = (void *)0x10;
                int malformedProtocolReferenceAnchor(void) { return 1; }
                """],
                compilerArguments: ["-O1"]
            )
            // dyld names the temporary directory by its real path, under
            // `/private`.
            let libraryName = "/" + (library as NSString).lastPathComponent
            guard let analyzer = CrossReferenceAnalyzer() else { return 3 }
            guard let imageIndex = analyzer.imagePaths.firstIndex(where: { $0.hasSuffix(libraryName) }) else { return 4 }
            guard let section = analyzer.images[imageIndex].sections64.first(where: { $0.sectionName == "__objc_protorefs" }) else { return 5 }
            let meaning = analyzer.symbolication(of: UInt64(section.address), inImageAt: imageIndex).meaning
            return meaning == .pointerSlot(.protocolReference, target: .unrecognized(address: 0x10)) ? EXIT_SUCCESS : 2
        } catch {
            return EXIT_FAILURE
        }
    }
}
