import Demangling
import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
import SwiftDiffing
import SwiftInterface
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

    /// 20 names in macOS 10.14.3 have a retroactive conformance in them that
    /// Swift 5 does not read, and get another.
    @Test("Every image with Swift 4.2 metadata in macOS 10.14.3 keeps its symbols and exports, and every one of a member can be read")
    func everyImage() throws {
        var respelledNames: Set<String> = []
        var unreadableNames: [String] = []
        for (installPath, machOFile) in try ArchivedSystem(version: "10.14.3").machOFiles(withSection: "__swift4_types") {
            let upgradedFile = try machOFile.upgradingSwiftMetadata()
            let skippedTables = upgradedFile.upgradedSwiftMetadataSource?.skippedRecords.filter { $0.section.hasPrefix("LC_") }
            #expect(skippedTables == [], "\(installPath)")
            let originalSymbols = Array(machOFile.symbols)
            let symbols = Array(upgradedFile.symbols)
            #expect(symbols.count >= originalSymbols.count, "\(installPath)")
            for (originalSymbol, symbol) in zip(originalSymbols, symbols) where originalSymbol.name != symbol.name {
                respelledNames.insert(symbol.name)
                #expect(originalSymbol.rawValue == symbol.rawValue, "\(installPath): \(symbol.name) has moved")
                #expect(!Self.isReadable(originalSymbol.name), "\(installPath): \(originalSymbol.name) became \(symbol.name)")
                #expect(Self.isReadable(symbol.name), "\(installPath): \(originalSymbol.name) became \(symbol.name)")
            }

            // The system's frameworks have most of their Swift names here alone.
            let originalExports = Array(machOFile.exportedSymbols)
            let originalExportedNames = Set(originalExports.map(\.name))
            let exports = Array(upgradedFile.exportedSymbols)
            let exportedNames = Set(exports.map(\.name))
            for originalExport in originalExports where !exportedNames.contains(originalExport.name) {
                let export = try #require(
                    exports.first { $0.offset == originalExport.offset && !originalExportedNames.contains($0.name) },
                    "\(installPath): \(originalExport.name) is no longer exported"
                )
                #expect(!Self.isReadable(originalExport.name), "\(installPath): \(originalExport.name) became \(export.name)")
                #expect(Self.isReadable(export.name), "\(installPath): \(originalExport.name) became \(export.name)")
                respelledNames.insert(export.name)
            }

            // Of what the image defines: the name of an import is another
            // image's. One ending in `WR` is of a helper nothing prints.
            let definedNames = symbols.filter { [.sect, .abs].contains($0.nlist.flags?.type) && $0.nlist.flags?.stab == nil }.map(\.name)
            unreadableNames += exportedNames.union(definedNames).filter { $0.hasPrefix("_$S") && !$0.hasSuffix("WR") && !Self.isReadable($0) }
        }
        #expect(unreadableNames == [])
        Swift.print("Respelled in macOS 10.14.3:\n    \(respelledNames.sorted().joined(separator: "\n    "))")
        // As macOS 10.14.4 has them, but for the prefix. TeaUI is there twice.
        #expect(respelledNames.isSuperset(of: [
            "_$S5TeaUI14TwoLabelButtonC12touchesBegan_4withyShySo7UITouchCG_So7UIEventCSgtF",
            "_$S8FMClient24VoiceAssistantSyncResultC7devices6anchorACShyAA0bC10DeviceNameCG_SStcfC",
            "_$S6AppKit21_NSViewQuickLookStateV5viewsShySo0C0CGvpZ",
        ]))
        #expect(respelledNames.count == 20)
    }

    private static func isReadable(_ symbolName: String) -> Bool {
        (try? demangleAsNodeTransient(symbolName)) != nil
    }

    @Test("The members of a class whose names had such a conformance in them are there")
    func membersWithRespelledNames() async throws {
        let machOFile = try ArchivedSystem(version: "10.14.3").machOFile(installedAt: "/System/iOSSupport/System/Library/PrivateFrameworks/Stocks/TeaUI.framework/Versions/A/TeaUI")
        let builder = try SwiftDiffableInterfaceBuilder(in: machOFile.upgradingSwiftMetadata())
        try await builder.prepare()
        let button = try #require(builder.snapshot().types.first { $0.name == "TeaUI.TwoLabelButton" })
        for name in ["touchesBegan", "touchesEnded", "touchesCancelled"] {
            #expect(button.members.contains { $0.kind == .function && $0.signature.contains(name) }, "no \(name)")
        }
    }
}
