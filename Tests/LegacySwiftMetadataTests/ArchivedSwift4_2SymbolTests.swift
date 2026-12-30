import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
import Testing

@Suite(.enabled(if: ArchivedSystem.isArchiveAvailable, "needs the archived macOS 10.12 to 10.15 files"))
struct ArchivedSwift4_2SymbolTests {
    private static func standardLibrary() throws -> UpgradedLibrary {
        try UpgradedLibrary(ArchivedSystem(version: "10.14.3").standardLibrary())
    }

    @Test("Every requirement of the standard library with a dispatch thunk has its name")
    func requirementNames() throws {
        let library = try Self.standardLibrary()
        let collectionNames = try library.requirementNames(of: library.protocol(named: "Swift.Collection"))
        #expect(collectionNames.contains("_$SSl10startIndex0B0QzvgTq"))
        #expect(collectionNames.contains("_$SSl5countSivgTq"))

        var namedRequirementCount = 0
        for swiftProtocol in try library.protocols {
            let protocolName = try library.name(of: swiftProtocol)
            let names = try library.requirementNames(of: swiftProtocol)
            for (requirement, name) in zip(swiftProtocol.requirements, names) {
                switch requirement.flags.kind {
                case .method, .`init`, .getter, .setter, .readCoroutine, .modifyCoroutine:
                    #expect((name != nil) == swiftProtocol.protocolFlags.isResilient, "\(protocolName): \(name ?? "a requirement without a name")")
                    if name != nil {
                        namedRequirementCount += 1
                        // Nobody else's symbol is there.
                        #expect(library.symbolNames(at: requirement.offset).count == 1, "\(protocolName): \(library.symbolNames(at: requirement.offset))")
                    }
                case .baseProtocol, .associatedTypeAccessFunction, .associatedConformanceAccessFunction, nil:
                    #expect(name == nil, "\(protocolName): \(name ?? "")")
                }
            }
        }
        #expect(namedRequirementCount == 621)
    }

    @Test("The standard library exports what it did, where it did, and the names of the requirements")
    func exports() throws {
        let library = try Self.standardLibrary()
        let originalExports = library.originalFile.exportedSymbols
        let exports = Dictionary(library.machOFile.exportedSymbols.map { ($0.name, ExportDescription($0)) }, uniquingKeysWith: { first, _ in first })
        #expect(exports.count == library.machOFile.exportedSymbols.count)
        let originalNames = Set(originalExports.map(\.name))
        let addedNames = Set(exports.keys).subtracting(originalNames)
        #expect(!addedNames.isEmpty)
        #expect(addedNames.allSatisfy { $0.hasSuffix("Tq") })
        #expect(exports.count == originalExports.count + addedNames.count)

        // The descriptors of types, protocols, conformances and contexts.
        let descriptorSuffixes = ["Mn", "Mp", "Mc", "MXM", "MXE", "MXX"]
        let linkEdit = try #require(library.originalFile.segments64.first { $0.segmentName == "__LINKEDIT" })
        for originalExport in originalExports {
            let original = ExportDescription(originalExport)
            let export = try #require(exports[original.name], "\(original.name) is no longer exported")
            guard export != original else { continue }
            var movedExport = original
            movedExport.offset = export.offset
            #expect(export == movedExport)
            #expect(descriptorSuffixes.contains { original.name.hasSuffix($0) }, "\(original.name) has moved")
            // This library is linked at zero, where an offset from the header
            // is an address.
            let newAddress = try UInt64(#require(export.offset))
            #expect(newAddress >= linkEdit.unsignedVirtualMemoryAddress, "\(original.name) is not on a new record")
        }

        // Twenty functions from all over the list.
        let functions = originalExports.filter { $0.name.hasSuffix("F") }.sorted { $0.name < $1.name }
        try #require(functions.count > 20)
        for index in stride(from: 0, to: functions.count, by: functions.count / 20) {
            #expect(exports[functions[index].name]?.offset == functions[index].offset, "\(functions[index].name)")
            #expect(try library.machOFile.symbolAddress(functions[index].name) == library.originalFile.symbolAddress(functions[index].name))
        }
    }

    @Test("Every image with Swift 4.2 metadata in macOS 10.14.3 keeps its symbols and exports")
    func everyImage() throws {
        for (installPath, machOFile) in try ArchivedSystem(version: "10.14.3").machOFiles(withSection: "__swift4_types") {
            let upgradedFile = try machOFile.upgradingSwiftMetadata()
            let skippedTables = upgradedFile.upgradedSwiftMetadataSource?.skippedRecords.filter { $0.section.hasPrefix("LC_") }
            #expect(skippedTables == [], "\(installPath)")
            let names = machOFile.symbols.map(\.name)
            #expect(Array(upgradedFile.symbols.prefix(names.count).map(\.name)) == names, "\(installPath)")
            let exportedNames = Set(upgradedFile.exportedSymbols.map(\.name))
            #expect(Set(machOFile.exportedSymbols.map(\.name)).isSubset(of: exportedNames), "\(installPath)")
        }
    }
}
