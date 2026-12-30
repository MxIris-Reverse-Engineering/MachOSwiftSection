import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import Testing

@Suite(.enabled(if: ArchivedSystem.isArchiveAvailable, "needs the archived macOS 10.12 to 10.15 files"))
struct ArchivedSwift3SymbolTests {
    /// Whether a name is of a function or table the compiler makes for itself,
    /// which no reader prints: what gives a witness table for an associated
    /// type, the offset of a requirement, and the thunks, specializations and
    /// outlined copies of functions.
    private static func isHelper(_ symbolName: String) -> Bool {
        if symbolName.hasPrefix("__T0") {
            return symbolName.hasSuffix("WT") || ["Tf", "Tg", "TG", "Tp", "TR", "TA", "Wy", "We"].contains { symbolName.contains($0) }
        }
        return ["__TWT", "__TWo", "__TPA", "__TTS", "__TTR"].contains { symbolName.hasPrefix($0) }
    }

    /// The names of what the file defines, each once, in the old manglings.
    private static func oldNames(of machOFile: MachOFile) -> [String] {
        let symbolNames = machOFile.symbols.filter { [.sect, .abs].contains($0.nlist.flags?.type) && $0.nlist.flags?.stab == nil }.map(\.name)
        return Set(symbolNames + machOFile.exportedSymbols.filter { $0.offset != nil }.map(\.name))
            .filter { $0.hasPrefix("__T") && !$0.hasPrefix("__Tt") }
            .sorted()
    }

    @Test("Nearly every symbol of the standard library gets a name of Swift 5", arguments: ["10.12.6", "10.13.6"])
    func standardLibrary(version: String) throws {
        let machOFile = try ArchivedSystem(version: version).standardLibrary()
        let library = try UpgradedLibrary(machOFile)
        #expect(library.source.skippedRecords.filter { $0.section.hasPrefix("LC_") }.isEmpty)

        let oldNames = Self.oldNames(of: machOFile)
        try #require(oldNames.count > 14000)
        let upgradedNames = Set(library.machOFile.symbols.map(\.name))
        let keptNames = oldNames.filter { upgradedNames.contains($0) }
        let keptHelperCount = keptNames.count(where: Self.isHelper)
        let keptDeclarationNames = keptNames.filter { !Self.isHelper($0) }
        Swift.print("libswiftCore of \(version): \(keptNames.count) of \(oldNames.count) names are kept, \(keptHelperCount) of them of helpers. The others:\n    \(keptDeclarationNames.joined(separator: "\n    "))")
        #expect(keptDeclarationNames.count * 100 <= oldNames.count)

        // The two tables agree, and an old name is kept in both or in none.
        let exportedNames = library.machOFile.exportedSymbols.map(\.name)
        #expect(Set(exportedNames).count == exportedNames.count)
        #expect(Set(exportedNames).isSubset(of: upgradedNames))
    }

    /// Those of constants and functions alone, in a system or two.
    @Test("An overlay without any Swift section has its symbols read", arguments: [
        ("10.12.6", ["CoreData", "Dispatch", "GLKit", "GameplayKit", "IOKit", "OpenCL"]),
        ("10.13.6", ["GLKit", "IOKit", "ModelIO", "SafariServices", "XPC"]),
    ] as [(String, [String])])
    func imagesWithoutSections(version: String, moduleNames: [String]) throws {
        for moduleName in moduleNames {
            let machOFile = try ArchivedSystem(version: version).machOFile(installedAt: "/System/Library/PrivateFrameworks/Swift/libswift\(moduleName).dylib")
            #expect(try machOFile.swiftMetadataLayoutVersion == nil, "\(moduleName)")
            let oldNames = Self.oldNames(of: machOFile)
            #expect(!oldNames.isEmpty, "\(moduleName)")
            let library = try UpgradedLibrary(machOFile)
            let upgradedNames = Set(library.machOFile.symbols.map(\.name))
            #expect(oldNames.filter { upgradedNames.contains($0) && !Self.isHelper($0) } == [], "\(moduleName)")
        }
    }

    @Test("Every image keeps its symbols where they are, whatever they are called", arguments: ["10.12.6", "10.13.6"])
    func everyImage(version: String) throws {
        let machOFiles = try ArchivedSystem(version: version).machOFiles(withSection: "__swift2_proto")
        try #require(!machOFiles.isEmpty)
        for (installPath, machOFile) in machOFiles {
            let library = try UpgradedLibrary(machOFile)
            let originalSymbols = Array(machOFile.symbols)
            let symbols = Array(library.machOFile.symbols)
            #expect(symbols.count == originalSymbols.count, "\(installPath)")
            for (originalSymbol, symbol) in zip(originalSymbols, symbols) where originalSymbol.name != symbol.name {
                #expect(originalSymbol.name.hasPrefix("__T") && symbol.name.hasPrefix("_$s"), "\(installPath): \(originalSymbol.name) became \(symbol.name)")
            }
        }
    }
}
