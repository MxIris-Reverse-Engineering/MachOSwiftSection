import Demangling
import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import Semantic
import SwiftInterface
import Testing

/// The names of conformances and extensions in macOS 10.12.6 and 10.13.6,
/// against those of 10.14.3, whose compiler was the first to write them as
/// Swift 5 does.
@Suite(.enabled(if: ArchivedSystem.isArchiveAvailable, "needs the archived macOS 10.12 to 10.15 files"))
struct ArchivedSwift3ConformanceNameTests {
    private static func installPath(of libraryName: String) -> String {
        "/System/Library/PrivateFrameworks/Swift/\(libraryName).dylib"
    }

    /// The trees of the symbols of Swift 4.2 and later that `isIncluded` holds
    /// for.
    private static func nodes(ofSymbolsIn machOFile: MachOFile, where isIncluded: (String) -> Bool) -> [Node] {
        Set(machOFile.symbols.map(\.name) + machOFile.exportedSymbols.map(\.name))
            .filter { ($0.hasPrefix("_$s") || $0.hasPrefix("_$S")) && isIncluded($0) }
            .sorted()
            .compactMap { try? demangleAsNode($0) }
    }

    // MARK: - Generic types

    /// They had no member at all: every symbol of one named the conformance
    /// with a generic signature around the type.
    @Test("A generic type of macOS 10.13.6 has the members its conformance is made of", arguments: [
        ("_JSONKeyedDecodingContainer", "KeyedDecodingContainerProtocol", ["func contains(", "func decodeNil(", "var codingPath:"]),
        ("_PlistKeyedEncodingContainer", "KeyedEncodingContainerProtocol", ["func encodeNil(", "func superEncoder(", "var codingPath:"]),
    ] as [(String, String, [String])])
    func membersOfGenericTypes(typeName: String, protocolName: String, members: [String]) async throws {
        let machOFile = try ArchivedSystem(version: "10.13.6").machOFile(installedAt: Self.installPath(of: "libswiftFoundation")).upgradingSwiftMetadata()
        let builder = try SwiftInterfaceBuilder(in: machOFile)
        try await builder.prepare()
        let interface = try await builder.printRoot().string
        let lines = interface.split(separator: "\n").map(String.init)
        let header = lines.firstIndex { $0.hasPrefix("extension ") && $0.contains(typeName) && $0.contains(": Swift.\(protocolName)") }
        let headerIndex = try #require(header, "no conformance of \(typeName) to \(protocolName)")
        let declaration = lines[headerIndex...].prefix { $0 != "}" }
        for member in members {
            #expect(declaration.contains { $0.contains(member) }, "no \(member) in:\n\(declaration.joined(separator: "\n"))")
        }
        // 10.14.3 has 38 and 37 members there.
        #expect(declaration.count > 30, "\(declaration.joined(separator: "\n"))")
    }

    @Test("No conformance of macOS 10.12.6 and 10.13.6 has a generic signature", arguments: ["10.12.6", "10.13.6"])
    func signaturesOfConformances(version: String) throws {
        let library = try UpgradedLibrary(ArchivedSystem(version: version).standardLibrary())
        var conformanceCount = 0
        for node in Self.nodes(ofSymbolsIn: library.machOFile, where: { $0.hasSuffix("WP") }) {
            for conformanceNode in node.filter({ $0.kind == .protocolConformance }) {
                conformanceCount += 1
                #expect(conformanceNode.children.first?.children.first?.kind != .dependentGenericType, "\(node.print(using: .default))")
            }
        }
        #expect(conformanceCount == (version == "10.12.6" ? 786 : 1272))
    }

    // MARK: - Types from C

    private struct ConformanceKey: Hashable {
        let conformingType: Node
        let swiftProtocol: Node
    }

    /// The modules the conformances of types from C are in, by the symbols of
    /// their witnesses, tables and descriptors.
    private static func conformancesOfImportedTypes(in machOFile: MachOFile) -> [ConformanceKey: Set<String>] {
        var modules: [ConformanceKey: Set<String>] = [:]
        for node in nodes(ofSymbolsIn: machOFile, where: { name in ["TW", "WP", "WG", "Wa", "Mc"].contains { name.hasSuffix($0) } }) {
            for conformanceNode in node.filter({ $0.kind == .protocolConformance }) {
                guard conformanceNode.children.count == 3, Swift3Mangling.isImportedFromC(conformanceNode.children[0]), let moduleName = conformanceNode.children[2].text else { continue }
                modules[ConformanceKey(conformingType: conformanceNode.children[0], swiftProtocol: conformanceNode.children[1]), default: []].insert(moduleName)
            }
        }
        return modules
    }

    /// Leaves out the images of 10.12.6 that make an enum for errors conform to
    /// something: there, whether a witness table is exported says nothing.
    @Test("A conformance of a type from C is in the module it is in in macOS 10.14.3", arguments: [
        ("10.12.6", "libswiftCoreMedia", 5), ("10.12.6", "libswiftFoundation", 30), ("10.12.6", "libswiftCoreGraphics", 10),
        ("10.13.6", "libswiftCoreMedia", 6), ("10.13.6", "libswiftFoundation", 200), ("10.13.6", "libswiftCoreGraphics", 25),
        ("10.13.6", "libswiftDispatch", 2), ("10.13.6", "libswiftAppKit", 15), ("10.13.6", "libswiftCloudKit", 8), ("10.13.6", "libswiftAVFoundation", 10),
    ] as [(String, String, Int)])
    func modulesOfConformances(version: String, libraryName: String, leastCount: Int) throws {
        let library = try UpgradedLibrary(ArchivedSystem(version: version).machOFile(installedAt: Self.installPath(of: libraryName)))
        let conformances = Self.conformancesOfImportedTypes(in: library.machOFile)
        let laterConformances = try Self.conformancesOfImportedTypes(in: ArchivedSystem(version: "10.14.3").machOFile(installedAt: Self.installPath(of: libraryName)))
        var commonCount = 0
        for (conformance, modules) in conformances {
            guard let laterModules = laterConformances[conformance] else { continue }
            commonCount += 1
            #expect(modules == laterModules, "\(conformance.conformingType.print(using: .default)): \(conformance.swiftProtocol.print(using: .default))")
        }
        #expect(commonCount >= leastCount)
    }

    // MARK: - Extensions

    /// The constrained extensions the symbols name, each once.
    private static func constrainedExtensions(in machOFile: MachOFile) -> Set<Node> {
        // Whatever is in one has its signature and its end in the name.
        Set(nodes(ofSymbolsIn: machOFile, where: { $0.contains("lE") }).flatMap { node in
            node.filter { $0.kind == .extension && $0.children.count == 3 }
        })
    }

    /// The one extended type with a single parameter it asks nothing of, as far
    /// as the standard library says: it conforms to nothing.
    private static let typesWithCountedParameter: Set<String> = ["Swift._NativeSetBuffer"]

    @Test("The constrained extensions of the standard library have the signatures of today", arguments: [
        ("10.12.6", 35, 4), ("10.13.6", 90, 60),
    ] as [(String, Int, Int)])
    func signaturesOfExtensions(version: String, leastCount: Int, leastLaterCount: Int) throws {
        let library = try UpgradedLibrary(ArchivedSystem(version: version).standardLibrary())
        let extensions = Self.constrainedExtensions(in: library.machOFile)
        #expect(extensions.count >= leastCount)
        for extensionNode in extensions {
            let countsParameters = extensionNode.children[2].children.contains { $0.kind == .dependentGenericParamCount }
            let extendedTypeName = extensionNode.children[1].print(using: .default)
            #expect(!countsParameters || Self.typesWithCountedParameter.contains(extendedTypeName), "\(extensionNode.print(using: .default))")
        }
        // The others were declared otherwise by then, or ask for what a
        // protocol says itself since.
        let laterExtensions = try Self.constrainedExtensions(in: ArchivedSystem(version: "10.14.3").standardLibrary())
        #expect(extensions.intersection(laterExtensions).count >= leastLaterCount)
    }
}
