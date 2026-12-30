import Demangling
import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
@_spi(Internals) import SwiftInspection
import Testing

@Suite(.enabled(if: ArchivedSystem.isArchiveAvailable, "needs the archived macOS 10.12 to 10.15 files"))
struct ArchivedSwift3ImportedTypeTests {
    /// The types from C the tree names, each by the kind it is mangled as and
    /// its name: `Class NSFileManager`. The struct made for an error enum goes
    /// by the enum, and a member of another type by both names.
    private static func importedTypes(in node: Node) -> [String] {
        let declarationKinds: Set<Node.Kind> = [.class, .structure, .enum, .protocol, .typeAlias]
        return node.filter { declarationKinds.contains($0.kind) && Swift3Mangling.isImportedFromC($0) }.map { declarationNode in
            "\(declarationNode.kind) \(name(of: declarationNode))"
        }
    }

    private static func name(of declarationNode: Node) -> String {
        guard let contextNode = declarationNode.children.at(0), let nameNode = declarationNode.children.at(1) else { return "?" }
        let ownName = nameNode.kind == .relatedEntityDeclName ? "error of \(nameNode.children.at(1)?.text ?? "?")" : nameNode.text ?? "?"
        return contextNode.kind == .module ? ownName : "\(name(of: contextNode)).\(ownName)"
    }

    /// Those in the symbols of the file.
    private static func importedTypes(inSymbolsOf machOFile: MachOFile) -> Set<String> {
        let symbolNames = Set(machOFile.symbols.map(\.name) + machOFile.exportedSymbols.map(\.name))
            .filter { ($0.hasPrefix("_$s") || $0.hasPrefix("_$S")) && ($0.contains("So") || $0.contains("SC")) }
        return Set(symbolNames.flatMap { symbolName in
            (try? demangleAsNode(symbolName)).map(importedTypes(in:)) ?? []
        })
    }

    /// Those in the mangled names of a file nobody rewrote. A name with a
    /// reference in it is read from behind that.
    private static func importedTypes(inNamesOf machOFile: MachOFile, section sectionName: String) throws -> Set<String> {
        let image = try LegacyImage(machOFile)
        guard let section = image.section(named: sectionName), section.size > 0 else { return [] }
        let names = try image.bytes(at: section.address, count: Int(section.size))
            .split { $0 <= 0x20 || $0 >= 0x7F }
            .map { String(decoding: $0, as: UTF8.self) }
            .filter { $0.contains("So") || $0.contains("SC") }
        return Set(Set(names).flatMap { mangledType in
            (try? demangleAsNode("$s" + mangledType)).map(importedTypes(in:)) ?? []
        })
    }

    /// Those in the records of a rewritten file: its descriptors, its fields
    /// and the associated types of its conformances.
    private static func importedTypes(inRecordsOf library: UpgradedLibrary) throws -> Set<String> {
        var nodes = try library.types.map { try SymbolicDemangler.demangleContext(for: $0.contextDescriptorWrapper, in: library.context) }
        for type in library.types {
            let fieldDescriptor = try type.typeContextDescriptorWrapper.typeContextDescriptor.fieldDescriptor(in: library.context)
            for record in try fieldDescriptor.records(in: library.context) {
                let mangledTypeName = try record.mangledTypeName(in: library.context)
                guard !mangledTypeName.isEmpty else { continue }
                try nodes.append(SymbolicDemangler.demangleType(for: mangledTypeName, in: library.context))
            }
        }
        if library.machOFile.sections64.contains(where: { $0.sectionName == "__swift5_assocty" }) {
            for associatedType in try library.machOFile.swift.associatedTypes {
                for record in associatedType.records {
                    try nodes.append(SymbolicDemangler.demangleType(for: record.substitutedTypeName(in: library.context), in: library.context))
                }
            }
        }
        return Set(nodes.flatMap(importedTypes(in:)))
    }

    private static func laterImportedTypes() throws -> Set<String> {
        var importedTypes: Set<String> = []
        for (version, layout) in [("10.14.3", "__swift4"), ("10.14.4", "__swift5"), ("10.15.7", "__swift5")] {
            let system = ArchivedSystem(version: version)
            for (_, machOFile) in try system.machOFiles(withSection: "\(layout)_typeref") {
                importedTypes.formUnion(Self.importedTypes(inSymbolsOf: machOFile))
                try importedTypes.formUnion(Self.importedTypes(inNamesOf: machOFile, section: "\(layout)_typeref"))
            }
        }
        return importedTypes
    }

    /// What no later image names.
    private static let unmatchedTypes: Set<String> = {
        // Enums that conform to protocols for errors in macOS 10.12, whose
        // overlays are gone or name them no more later on, and what is in the
        // BusinessChat of 10.13 alone.
        var unmatchedTypes: Set<String> = [
            "Structure CBATTError", "Structure CBError", "Structure CLError", "Structure EKErrorCode", "Structure GKErrorCode",
            "Structure LAError", "Structure MCErrorCode", "Structure WKErrorCode",
            "Protocol BCMessageProtocol", "Structure error of PKPaymentErrorCode", "Structure PKPaymentErrorCode",
        ]
        // Called `simd_double2x2` and so on from macOS 10.13 on.
        for scalar in ["double", "float"] {
            for columnCount in 2 ... 4 {
                for rowCount in 2 ... 4 {
                    unmatchedTypes.insert("TypeAlias matrix_\(scalar)\(columnCount)x\(rowCount)")
                }
            }
        }
        return unmatchedTypes
    }()

    @Test("Every type from C has a name and a kind some later system has it by", arguments: ["10.12.6", "10.13.6"])
    func namesAndKinds(version: String) throws {
        let laterTypes = try Self.laterImportedTypes()
        try #require(laterTypes.contains("Class NSFileManager"))
        var importedTypeCount = 0
        for sectionName in ["__swift2_proto", "__swift2_types"] {
            for (installPath, machOFile) in try ArchivedSystem(version: version).machOFiles(withSection: sectionName) {
                let library = try UpgradedLibrary(machOFile)
                let importedTypes = try Self.importedTypes(inSymbolsOf: library.machOFile).union(Self.importedTypes(inRecordsOf: library))
                importedTypeCount += importedTypes.count
                let unknownTypes = importedTypes.subtracting(laterTypes).subtracting(Self.unmatchedTypes)
                #expect(unknownTypes.isEmpty, "\(version)\(installPath): \(unknownTypes.sorted())")
            }
        }
        #expect(importedTypeCount > 100)
    }

    /// The whole of what these two overlays declare on types from C, apart from
    /// what takes a closure: whether that escapes is another difference.
    @Test("A property of a type from C has the symbol it has in macOS 10.14.3", arguments: ["libswiftDispatch", "libswiftCoreGraphics"])
    func propertiesOfTypes(libraryName: String) throws {
        let installPath = "/System/Library/PrivateFrameworks/Swift/\(libraryName).dylib"
        let library = try UpgradedLibrary(ArchivedSystem(version: "10.13.6").machOFile(installedAt: installPath))
        let laterFile = try ArchivedSystem(version: "10.14.3").machOFile(installedAt: installPath)

        func getters(of machOFile: MachOFile) -> Set<Node> {
            Set(Set(machOFile.symbols.map(\.name)).compactMap { symbolName in
                guard symbolName.hasSuffix("vg") || symbolName.hasSuffix("vgZ"), let node = try? demangleAsNode(symbolName), !Self.importedTypes(in: node).isEmpty else { return nil }
                return node
            })
        }
        let currentGetters = getters(of: library.machOFile)
        try #require(currentGetters.count > 10)
        let missingGetters = currentGetters.subtracting(getters(of: laterFile))
        #expect(missingGetters.isEmpty, "\(missingGetters.map { $0.print(using: .default) }.sorted())")
    }
}
