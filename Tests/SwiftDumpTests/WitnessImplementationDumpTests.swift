import Foundation
import Testing
import MachOKit
import MachOFoundation
import MachOSwiftSection
import SwiftDump
@_spi(Internals) import SwiftDeclarationRendering
import SwiftSectionTestingSupport
import SwiftSectionFixtureSupport
import Semantic
import Demangling

/// How the dump asks a witness implementation provider about each protocol
/// witness and prints the answer. The provider here is a double answering
/// from fixed tables; the provider that reads the code lives with the
/// cross-reference analysis, which moved out of this repository.
struct WitnessImplementationDumpTests {
    /// `WitnessProbeRequirements` has seven requirements: a base protocol, an
    /// associated type and five functions — a static method, an instance
    /// method, a getter, an async method and a method returning the associated
    /// type. Declared in this module for a non-generic type, its conformance
    /// has no resilient witnesses; the conformance to `Equatable`, a protocol
    /// of another module, has one.
    private static let fixtureSource = """
    public protocol WitnessProbeBase {}

    protocol WitnessProbeRequirements: WitnessProbeBase {
        associatedtype Item
        static func make() -> Self
        func run(_ count: Int) -> Int
        var value: Int { get }
        func work() async -> Int
        func element() -> Item
    }

    struct WitnessProbeConformer: WitnessProbeRequirements, Equatable {
        var stored: Int
        static func make() -> WitnessProbeConformer { WitnessProbeConformer(stored: 1) }
        func run(_ count: Int) -> Int { count + stored }
        var value: Int { stored }
        func work() async -> Int { stored }
        func element() -> String { String(stored) }
    }

    extension WitnessProbeConformer: WitnessProbeBase {}

    // Gives the library the `__DATA` segment every on-the-fly fixture here carries.
    public final class WitnessProbeAnchor {
        public init() {}
    }

    public func makeWitnessProbe() -> Any { WitnessProbeConformer(stored: 2) }
    """

    private struct FixtureLookupError: Swift.Error, CustomStringConvertible {
        let description: String
    }

    private func loadFixture() throws -> MachOFile {
        let libraryURL = try FixtureCompiler.shared.dynamicLibrary(named: "WitnessProbe", language: .swift, source: Self.fixtureSource)
        return try HostSlice.machOFile(at: libraryURL)
    }

    /// The conformance of `WitnessProbeConformer` whose declaration ends with
    /// `protocolName`.
    private func conformance(endingWith protocolName: String, in machOFile: MachOFile) async throws -> ProtocolConformance {
        for descriptor in try machOFile.swift.protocolConformanceDescriptors {
            let conformance = try ProtocolConformance(descriptor: descriptor, in: machOFile.context)
            let declaration = try await ProtocolConformanceDumper(conformance, using: .demangleOptions(.test), in: machOFile).declaration.string
            if declaration.contains("WitnessProbeConformer:"), declaration.hasSuffix(protocolName) {
                return conformance
            }
        }
        throw FixtureLookupError(description: "no conformance of WitnessProbeConformer to \(protocolName)")
    }

    private func dump(_ conformance: ProtocolConformance, provider: (any WitnessImplementationProviding)?, printsSlotAddresses: Bool, in machOFile: MachOFile) async throws -> String {
        var configuration = DumperConfiguration.demangleOptions(.test)
        configuration.printConformancePWTAddress = printsSlotAddresses
        configuration.witnessImplementationProvider = provider
        return try await ProtocolConformanceDumper(conformance, using: configuration, in: machOFile).body.string
    }

    private func commentLines(of output: String) -> [String] {
        output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.hasPrefix("//") }
    }

    /// The unslid address of the symbol named exactly `name`.
    private func address(ofSymbolNamed name: String, in machOFile: MachOFile) throws -> UInt64 {
        for symbol in machOFile.symbols where symbol.name == name {
            return UInt64(symbol.offset)
        }
        throw FixtureLookupError(description: "no symbol \(name)")
    }

    // MARK: - Asking

    @Test func withoutProviderNoWitnessLineIsPrinted() async throws {
        let machOFile = try loadFixture()
        let conformance = try await conformance(endingWith: "WitnessProbeRequirements", in: machOFile)

        let bare = try await dump(conformance, provider: nil, printsSlotAddresses: false, in: machOFile)
        #expect(bare.hasSuffix("{}"))

        let withSlots = try await dump(conformance, provider: nil, printsSlotAddresses: true, in: machOFile)
        #expect(withSlots.contains("Protocol Witness Table["))
        #expect(!withSlots.contains("Witness:"))
    }

    @Test func providerListsRequirementsWithoutSlotAddresses() async throws {
        let machOFile = try loadFixture()
        let conformance = try await conformance(endingWith: "WitnessProbeRequirements", in: machOFile)

        let output = try await dump(conformance, provider: WitnessImplementationProviderDouble(), printsSlotAddresses: false, in: machOFile)
        let lines = commentLines(of: output)
        #expect(!output.contains("Protocol Witness Table["))
        #expect(lines.filter { $0.hasPrefix("// Kind:") }.count == 7)
    }

    @Test func onlyFunctionRequirementsAreAsked() async throws {
        let machOFile = try loadFixture()
        let conformance = try await conformance(endingWith: "WitnessProbeRequirements", in: machOFile)

        let sites = ConformanceWitnessSites.sites(of: conformance, in: machOFile)
        #expect(sites.count == 5)
        #expect(sites.filter { $0.recordKind == .asyncFunctionPointer }.count == 1)

        // The double decodes no slot, so every witness asked about says so.
        let output = try await dump(conformance, provider: WitnessImplementationProviderDouble(), printsSlotAddresses: true, in: machOFile)
        let undecodedLines = commentLines(of: output).filter { $0 == "// Witness: the slot's content could not be decoded" }
        #expect(undecodedLines.count == 5)
    }

    @Test func tailCallThunkPrintsEntryAndImplementation() async throws {
        let machOFile = try loadFixture()
        let conformance = try await conformance(endingWith: "WitnessProbeRequirements", in: machOFile)
        let firstSite = try #require(ConformanceWitnessSites.sites(of: conformance, in: machOFile).first)
        guard case .slot(let slotAddress) = firstSite.location else {
            Issue.record("a conformance without resilient witnesses is read from its slots")
            return
        }

        let provider = WitnessImplementationProviderDouble(
            slotContents: [slotAddress: .address(0x1000)],
            implementations: [0x1000: WitnessImplementation(entryAddress: 0x1000, address: 0x2000, name: nil, references: [.namedFunction("_swift_getKeyPath")])]
        )
        let lines = commentLines(of: try await dump(conformance, provider: provider, printsSlotAddresses: false, in: machOFile))
        let witnessIndex = try #require(lines.firstIndex(of: "// Witness: 0x1000 tail-calls 0x2000 (no symbol)"))
        #expect(lines[witnessIndex + 1] == "// 0x2000 references:")
        #expect(lines[witnessIndex + 2] == "//   swift_getKeyPath")
    }

    @Test func asyncRequirementFollowsTheAsyncFunctionPointer() async throws {
        let machOFile = try loadFixture()
        let conformance = try await conformance(endingWith: "WitnessProbeRequirements", in: machOFile)
        let asyncSite = try #require(ConformanceWitnessSites.sites(of: conformance, in: machOFile).first { $0.recordKind == .asyncFunctionPointer })
        guard case .slot(let slotAddress) = asyncSite.location else {
            Issue.record("a conformance without resilient witnesses is read from its slots")
            return
        }

        // The witness thunk of `work()` and the async function pointer record
        // the slot holds instead of it.
        let recordName = try #require(machOFile.symbols.map(\.name).first { $0.hasSuffix("TWTu") && $0.contains("4work") })
        let recordAddress = try address(ofSymbolNamed: recordName, in: machOFile)
        let thunkAddress = try address(ofSymbolNamed: String(recordName.dropLast(2)), in: machOFile)

        let provider = WitnessImplementationProviderDouble(
            slotContents: [slotAddress: .address(recordAddress)],
            implementations: [thunkAddress: WitnessImplementation(entryAddress: thunkAddress, address: thunkAddress, name: "_probeAsyncWitness")]
        )
        let lines = commentLines(of: try await dump(conformance, provider: provider, printsSlotAddresses: false, in: machOFile))
        #expect(lines.contains("// Witness: 0x\(String(thunkAddress, radix: 16, uppercase: true)) probeAsyncWitness"))
    }

    @Test func unknownRecordKindFallsBackToTheFunctionPointerRecord() async throws {
        let machOFile = try loadFixture()
        let recordName = try #require(machOFile.symbols.map(\.name).first { $0.hasSuffix("TWTu") && $0.contains("4work") })
        let recordAddress = try address(ofSymbolNamed: recordName, in: machOFile)
        let thunkAddress = try address(ofSymbolNamed: String(recordName.dropLast(2)), in: machOFile)
        let provider = WitnessImplementationProviderDouble(
            implementations: [thunkAddress: WitnessImplementation(entryAddress: thunkAddress, address: thunkAddress, name: nil)]
        )

        let answer = WitnessImplementationLines.answer(for: WitnessSite(location: .record(address: recordAddress), recordKind: .unknown), provider: provider, in: machOFile)
        #expect(answer == .implementation(WitnessImplementation(entryAddress: thunkAddress, address: thunkAddress, name: nil)))

        let missing = WitnessImplementationLines.answer(for: WitnessSite(location: .record(address: recordAddress), recordKind: .unknown), provider: WitnessImplementationProviderDouble(), in: machOFile)
        #expect(missing == .notAFunction(address: recordAddress))
    }

    @Test func resilientWitnessWithoutSymbolPrintsWitnessLines() async throws {
        let machOFile = try loadFixture()
        let conformance = try await conformance(endingWith: "Equatable", in: machOFile)
        #expect(!conformance.resilientWitnesses.isEmpty)
        let site = try #require(ConformanceWitnessSites.sites(of: conformance, in: machOFile).first)
        // `==` is declared in another image: only its descriptor's symbol is
        // there to say it is a method.
        #expect(site.recordKind == .unknown)
        guard case .record(let recordAddress) = site.location else {
            Issue.record("a resilient witness is read from its record")
            return
        }

        let provider = WitnessImplementationProviderDouble(
            implementations: [recordAddress: WitnessImplementation(entryAddress: recordAddress, address: recordAddress, name: nil, references: [.unnamedFunction(address: 0x3000)])]
        )
        let lines = commentLines(of: try await dump(conformance, provider: provider, printsSlotAddresses: false, in: machOFile))
        let witnessIndex = try #require(lines.firstIndex(of: "// Witness: 0x\(String(recordAddress, radix: 16, uppercase: true)) (no symbol)"))
        #expect(lines[witnessIndex + 2] == "//   sub_3000")
    }

    // MARK: - Printing

    @Test func unnamedImplementationListsReferencesInFirstUseOrder() async {
        let implementation = WitnessImplementation(entryAddress: 0x10, address: 0x20, name: nil, references: [
            .unnamedFunction(address: 0x1C53EBAD4),
            .namedFunction("_swift_getKeyPath"),
            .namedFunction("_$sSi1poiyS2i_SitFZ"),
            .swiftType(mangledName: "Si"),
            .objectiveCClass(name: "NSObject"),
            .objectiveCInstanceVariable(className: "NSView", name: "_frame"),
            .selector("init"),
            .string("line\none"),
        ])
        let texts = await WitnessImplementationLines.commentTexts(for: .implementation(implementation), demangleResolver: .options(.default))
        #expect(texts.count == 10)
        #expect(texts[0] == "Witness: 0x10 tail-calls 0x20 (no symbol)")
        #expect(texts[1] == "0x20 references:")
        #expect(texts[2] == "  sub_1C53EBAD4")
        #expect(texts[3] == "  swift_getKeyPath")
        #expect(texts[4].contains("+") && texts[4].contains("Int"))
        #expect(texts[5].hasPrefix("  type ") && texts[5].contains("Int"))
        #expect(texts[6] == "  class NSObject")
        #expect(texts[7] == "  ivar NSView._frame")
        #expect(texts[8] == "  selector init")
        #expect(texts[9] == "  \"line\\none\"")
    }

    @Test func namedImplementationPrintsNameAndFoldedNamesWithoutReferences() async {
        let implementation = WitnessImplementation(
            entryAddress: 0x10,
            address: 0x10,
            name: "_$sSi1poiyS2i_SitFZ",
            foldedSymbolNames: ["_folded_helper"],
            references: [.selector("ignored")]
        )
        let texts = await WitnessImplementationLines.commentTexts(for: .implementation(implementation), demangleResolver: .options(.default))
        #expect(texts.count == 1)
        #expect(texts[0].hasPrefix("Witness: 0x10 ") && texts[0].contains("+"))
        #expect(texts[0].hasSuffix(" (identical code folding put 1 other symbol at this address)"))
    }

    @Test("A Swift name is demangled whichever compiler wrote it, with the underscore of a symbol or without", arguments: ["$s", "_$s", "$S", "_$S"])
    func swiftNamesOfEveryPrefix(prefix: String) async {
        let texts = await WitnessImplementationLines.commentTexts(for: .boundSymbol(name: "\(prefix)5Other4BaseC4drawyyF"), demangleResolver: .options(.default))
        #expect(texts == ["Witness: bound to Other.Base.draw() -> ()"])
    }

    /// Identical code folding put over a thousand symbols on one SwiftUI
    /// witness address; listing every one made a 2 GB dump of the image's
    /// conformances. Only their number is printed.
    @Test func foldedSymbolsAreCountedNotListed() async {
        let implementation = WitnessImplementation(
            entryAddress: 0x10,
            address: 0x20,
            name: "_first_name",
            foldedSymbolNames: (0 ..< 1500).map { "_folded_\($0)" }
        )
        let texts = await WitnessImplementationLines.commentTexts(for: .implementation(implementation), demangleResolver: .options(.default))
        #expect(texts == ["Witness: 0x10 tail-calls 0x20 first_name (identical code folding put 1500 other symbols at this address)"])
    }

    @Test func deletedMethodSlotExplainsTheRemovedWitness() async {
        let deletedText = "Witness: swift_deletedMethodError (the optimizer removed this requirement's witness because nothing calls it; calling it traps)"
        #expect(await WitnessImplementationLines.commentTexts(for: .boundSymbol(name: "_swift_deletedMethodError"), demangleResolver: .options(.default)) == [deletedText])
        let resolvedInCache = WitnessImplementation(entryAddress: 0x10, address: 0x10, name: "_swift_deletedMethodError")
        #expect(await WitnessImplementationLines.commentTexts(for: .implementation(resolvedInCache), demangleResolver: .options(.default)) == [deletedText])
        #expect(await WitnessImplementationLines.commentTexts(for: .boundSymbol(name: "_other_function"), demangleResolver: .options(.default)) == ["Witness: bound to other_function"])
    }

    @Test func unreadableWitnessesSayWhy() async {
        #expect(await WitnessImplementationLines.commentTexts(for: .notAFunction(address: 0xAB), demangleResolver: .options(.default)) == ["Witness: 0xAB (not the start of a function)"])
        #expect(await WitnessImplementationLines.commentTexts(for: .undecodedSlot, demangleResolver: .options(.default)) == ["Witness: the slot's content could not be decoded"])
    }
}
