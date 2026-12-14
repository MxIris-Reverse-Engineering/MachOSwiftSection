import Foundation
import Testing
import MachOKit
import MachOSwiftSection
import SwiftSectionKit
@_spi(Internals) import SwiftDeclarationRendering
import SwiftSectionTestingSupport
import SwiftSectionFixtureSupport

/// The `dump` request's witness implementation seam: a host hands in a
/// factory, and the dump prints under every function-kind witness what the
/// provider it builds answers. The provider that reads arm64 code lives
/// outside this package (evolution proposal
/// `move-disassembly-from-open-source-packages`); here a double stands in.
@Suite
struct DumpRequestWitnessProviderTests {
    /// A protocol of the library itself, for a non-generic type: its
    /// conformance has no resilient witnesses, so its two function
    /// requirements are read from witness table slots.
    private static let fixtureLibrarySource = """
    protocol InjectedWitnessRequirements {
        func run(_ count: Int) -> Int
        var value: Int { get }
    }

    struct InjectedWitnessConformer: InjectedWitnessRequirements {
        var stored: Int
        func run(_ count: Int) -> Int { count + stored }
        var value: Int { stored }
    }

    // Gives the library the `__DATA` segment every on-the-fly fixture here carries.
    public final class InjectedWitnessAnchor {
        public init() {}
    }

    public func makeInjectedWitness() -> Any { InjectedWitnessConformer(stored: 2) }
    """

    private struct ProviderUnavailable: Error, CustomStringConvertible {
        var description: String { "the input carries no arm64 code" }
    }

    private static func fixtureInput() throws -> MachOSource {
        let libraryURL = try FixtureCompiler.shared.dynamicLibrary(named: "InjectedWitness", language: .swift, source: Self.fixtureLibrarySource)
        return .file(path: libraryURL.path, architecture: nil)
    }

    private static func dump(_ source: MachOSource, witnessImplementationProviderFactory: DumpRequest.WitnessImplementationProviderFactory?) async throws -> RecordingOutput {
        let output = RecordingOutput()
        try await DumpRequest(
            source: source,
            sections: .only([.protocolConformances]),
            witnessImplementationProviderFactory: witnessImplementationProviderFactory
        ).run(output: output, environment: .testing)
        return output
    }

    private static func witnessLines(of product: String) -> [String] {
        product.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("// Witness:") }
    }

    @Test func dumpPrintsWitnessLinesFromAnInjectedProvider() async throws {
        let source = try Self.fixtureInput()
        let output = try await Self.dump(source) { factorySource, machOFile in
            #expect(factorySource == source)
            // Every slot the dump reads binds, in this double, to one symbol.
            var slotContents: [UInt64: WitnessTableSlotContent] = [:]
            for conformance in try machOFile.swift.protocolConformances {
                for site in ConformanceWitnessSites.sites(of: conformance, in: machOFile) {
                    if case .slot(let slotAddress) = site.location {
                        slotContents[slotAddress] = .boundSymbol(name: "_injectedWitnessTarget")
                    }
                }
            }
            return WitnessImplementationProviderDouble(slotContents: slotContents)
        }

        #expect(output.messages(of: .warning).isEmpty, "\(output.diagnostics)")
        let witnessLines = Self.witnessLines(of: output.printedProduct)
        #expect(witnessLines == Array(repeating: "// Witness: bound to injectedWitnessTarget", count: 2), "\(output.printedProduct)")
    }

    @Test func withoutAFactoryTheDumpPrintsNoWitnessLine() async throws {
        let output = try await Self.dump(try Self.fixtureInput(), witnessImplementationProviderFactory: nil)
        #expect(output.printedProduct.contains("InjectedWitnessConformer"))
        #expect(Self.witnessLines(of: output.printedProduct).isEmpty)
    }

    @Test func aFailingProviderFactoryWarnsAndPrintsTheDumpWithoutWitnessLines() async throws {
        let output = try await Self.dump(try Self.fixtureInput()) { _, _ in
            throw ProviderUnavailable()
        }

        let warnings = output.messages(of: .warning)
        #expect(warnings.count == 1, "\(output.diagnostics)")
        #expect(warnings.first?.contains("the input carries no arm64 code") == true, "\(warnings)")
        #expect(output.messages(of: .error).isEmpty, "\(output.diagnostics)")
        #expect(output.printedProduct.contains("InjectedWitnessConformer"))
        #expect(Self.witnessLines(of: output.printedProduct).isEmpty, "\(output.printedProduct)")
    }
}
