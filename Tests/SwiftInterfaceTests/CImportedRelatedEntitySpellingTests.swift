import Foundation
import Testing
import MachOKit
import MachOFoundation
import MachOSwiftSection
@_spi(Support) @testable import SwiftPrinting
@_spi(Support) @testable import SwiftInterface
@_spi(Internals) import SwiftInspection
import Semantic
import SwiftSectionFixtureSupport

/// The error struct the Clang importer synthesizes for an `NS_ERROR_ENUM`
/// lives in `__C_Synthesized`, and its mangling names it through the C enum it
/// is related to: `SC14ProbeErrorCodeLeV` is
/// `__C_Synthesized.related decl 'e' for ProbeErrorCode`. Every module using it
/// carries its own descriptor and conformances, so a Swift image's interface
/// prints its extensions, the `_ErrorType` witness of the code enum and the
/// fields holding it.
///
/// The type printer handled the plain identifier only, and printed the
/// `relatedEntityDeclName` as nothing: `extension __C_Synthesized.: …`,
/// `typealias _ErrorType = __C_Synthesized.`, `var error: __C_Synthesized.`. Spelling Swift names, the
/// reference now prints the name the descriptor gives the struct — the name its
/// declaration prints — and spelling C names it prints the mangling's spelling
/// whole, as the Demangling printer does.
@Suite
struct CImportedRelatedEntitySpellingTests {
    private static let bridgingHeader = """
    #import <Foundation/Foundation.h>

    extern NSErrorDomain const ProbeErrorDomain;

    typedef NS_ERROR_ENUM(ProbeErrorDomain, ProbeErrorCode) {
        ProbeErrorCodeFirst = 1,
        ProbeErrorCodeSecond = 2,
    };
    """

    /// `Anchor` keeps a `__DATA` segment in the dylib. `hashValue(of:)` makes
    /// the compiler emit the synthesized struct's conformances into the image,
    /// and `errorType(of:)` the code enum's `_ErrorCodeProtocol` conformance
    /// with its `_ErrorType` witness.
    private static let source = """
    import Foundation

    public final class Anchor {}

    public struct Holder {
        public var error: ProbeError
        public var code: ProbeError.Code
    }

    @inline(never) public func hashValue<Value: Hashable>(of value: Value) -> Int { value.hashValue }
    @inline(never) public func errorType<Code: _ErrorCodeProtocol>(of code: Code) -> Any.Type { Code._ErrorType.self }

    public func exercise(_ holder: Holder) -> (Int, Any.Type) {
        (hashValue(of: holder.error), errorType(of: holder.code))
    }
    """

    /// The library is only ever read as a file, so the error domain the
    /// synthesized conformances refer to may stay undefined (`-U`).
    private static let libraryResult = Result<URL, any Swift.Error> {
        let headerDirectoryURL = FileManager.default.temporaryDirectory
            .appending(component: "CImportedRelatedEntitySpellingTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: headerDirectoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: headerDirectoryURL) }
        let headerURL = headerDirectoryURL.appending(component: "ProbeRelatedEntity-Bridging-Header.h")
        try bridgingHeader.write(to: headerURL, atomically: true, encoding: .utf8)
        return try FixtureCompiler.shared.dynamicLibrary(
            named: "ProbeRelatedEntity",
            language: .swift,
            sourceFiles: [FixtureSourceFile(name: "ProbeRelatedEntity.swift", contents: source)],
            arguments: [
                "-swift-version", "5", "-target", "arm64-apple-macosx15.0",
                "-import-objc-header", headerURL.path,
                "-Xlinker", "-U", "-Xlinker", "_ProbeErrorDomain",
            ]
        )
    }

    private static let synthesizedErrorSwiftName = "ProbeError"
    private static let synthesizedErrorCSpelling = "__C_Synthesized.related decl 'e' for ProbeErrorCode"

    private func loadMachOFile() throws -> MachOFile {
        try HostSlice.machOFile(at: Self.libraryResult.get())
    }

    private func interface(spelling: CImportedTypeNameSpelling) async throws -> String {
        var printConfiguration = SwiftDeclarationPrintConfiguration()
        printConfiguration.cImportedTypeNameSpelling = spelling
        var configuration = SwiftInterfaceBuilderConfiguration()
        configuration.printConfiguration = printConfiguration
        let builder = try SwiftInterfaceBuilder(configuration: configuration, eventHandlers: [], in: loadMachOFile())
        try await builder.prepare()
        return try await builder.printRoot().string
    }

    private func trimmedLines(of interface: String) -> [String] {
        interface.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    @Test func nameTableKnowsTheSynthesizedErrorStruct() throws {
        let machOFile = try loadMachOFile()
        let descriptors = try machOFile.swift.typeContextDescriptors
        let table = CImportedTypeSwiftNameTable(typeContextDescriptors: descriptors, in: machOFile.context)
        var swiftNames: [String] = []
        for descriptorWrapper in descriptors {
            let descriptor = descriptorWrapper.typeContextDescriptor
            guard descriptor.hasImportInfo, (try descriptor.typeImportInfo(in: machOFile.context))?.isRelatedEntity == true else { continue }
            let identity = try SymbolicDemangler.demangleContext(for: descriptorWrapper.asContextDescriptorWrapper, in: machOFile.context)
            swiftNames.append(table.swiftName(forIdentity: identity) ?? "<none>")
        }
        #expect(swiftNames == [Self.synthesizedErrorSwiftName])
    }

    @Test func swiftNameSpellingPrintsTheDescriptorsName() async throws {
        let lines = trimmedLines(of: try await interface(spelling: .swiftName))
        let extensionHeaders = lines.filter { $0.hasPrefix("extension \(Self.synthesizedErrorSwiftName): ") }
        #expect(extensionHeaders.contains { $0.contains("Swift.Hashable") }, "\(lines.filter { $0.hasPrefix("extension ") })")
        #expect(lines.contains("typealias _ErrorType = \(Self.synthesizedErrorSwiftName)"), "\(lines.filter { $0.hasPrefix("typealias _ErrorType") })")
        #expect(lines.contains("var error: \(Self.synthesizedErrorSwiftName)"), "\(lines.filter { $0.hasPrefix("var error") })")
        #expect(!lines.contains { $0.contains("__C_Synthesized") }, "\(lines.filter { $0.contains("__C_Synthesized") })")
    }

    @Test func cNameSpellingPrintsTheManglingsSpelling() async throws {
        let lines = trimmedLines(of: try await interface(spelling: .cName))
        let extensionHeaders = lines.filter { $0.hasPrefix("extension \(Self.synthesizedErrorCSpelling): ") }
        #expect(extensionHeaders.contains { $0.contains("Swift.Hashable") }, "\(lines.filter { $0.hasPrefix("extension ") })")
        #expect(lines.contains("typealias _ErrorType = \(Self.synthesizedErrorCSpelling)"), "\(lines.filter { $0.hasPrefix("typealias _ErrorType") })")
        #expect(lines.contains("var error: \(Self.synthesizedErrorCSpelling)"), "\(lines.filter { $0.hasPrefix("var error") })")
    }

    /// No print of the struct may leave its name out, whatever the spelling:
    /// the module is followed by the mangling's spelling or by nothing at all.
    @Test(arguments: CImportedTypeNameSpelling.allCases)
    func noReferenceEndsAtTheModule(spelling: CImportedTypeNameSpelling) async throws {
        let lines = trimmedLines(of: try await interface(spelling: spelling))
        let namelessReferences = lines.filter { $0.replacingOccurrences(of: "__C_Synthesized.related decl", with: "").contains("__C_Synthesized.") }
        #expect(namelessReferences.isEmpty, "\(namelessReferences)")
    }
}
