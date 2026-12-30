import Demangling
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
@_spi(Internals) import SwiftInspection
import Testing

@Suite(.enabled(if: ArchivedSystem.isArchiveAvailable, "needs the archived macOS 10.12 to 10.15 files"))
struct ArchivedSwift4_2TypeTests {
    /// The framework's own types and their stored properties. A private type
    /// is named without its discriminator, which is not in the 4.2 records.
    private struct Declarations: Equatable {
        var typeNames: [String] = []
        var storedProperties: [String] = []

        /// Types imported from C are left out: which of them an image has a
        /// record of is up to the compiler.
        init(of machOFile: MachOFile) throws {
            let context = machOFile.context
            for type in try machOFile.swift.types {
                let descriptor = type.typeContextDescriptorWrapper.typeContextDescriptor
                guard try !descriptor.isCImportedContextDescriptor(in: context) else { continue }
                let typeName = try SymbolicDemangler.demangleContext(for: type.contextDescriptorWrapper, in: context).print(using: .interfaceBuilderOnly)
                typeNames.append(typeName)
                if case .enum = type { continue }
                for record in try descriptor.fieldDescriptor(in: context).records(in: context) {
                    let fieldType = try SymbolicDemangler.demangleType(for: record.mangledTypeName(in: context), in: context).print(using: .interfaceBuilderOnly)
                    try storedProperties.append("\(typeName).\(record.fieldName(in: context)): \(fieldType)")
                }
            }
            typeNames.sort()
            storedProperties.sort()
        }
    }

    /// The same framework, built by the compiler before the change of layout
    /// and by the one after it.
    @Test("CoreKnowledge reads the same in macOS 10.14.3 as in 10.14.4")
    func coreKnowledge() throws {
        let installPath = "/System/Library/PrivateFrameworks/CoreKnowledge.framework/Versions/A/CoreKnowledge"
        let upgradedFile = try ArchivedSystem(version: "10.14.3").machOFile(installedAt: installPath).upgradingSwiftMetadata()
        let source = try #require(upgradedFile.upgradedSwiftMetadataSource)
        #expect(source.skippedRecords.isEmpty, "\(source.skippedRecords.map(\.description).joined(separator: "\n"))")

        let upgradedDeclarations = try Declarations(of: upgradedFile)
        let currentDeclarations = try Declarations(of: ArchivedSystem(version: "10.14.4").machOFile(installedAt: installPath))
        #expect(upgradedDeclarations.typeNames.count == 54)
        #expect(upgradedDeclarations.typeNames == currentDeclarations.typeNames)
        #expect(!upgradedDeclarations.storedProperties.isEmpty)
        #expect(upgradedDeclarations.storedProperties == currentDeclarations.storedProperties)
    }

    /// The expected spellings are read off the file of macOS 10.14.4.
    @Test("A constraint of the standard library is spelled in macOS 10.14.3 as in 10.14.4", arguments: [
        ("FlattenSequence", ["x", "7ElementSTQz"]),
        ("JoinedSequence", ["x", "7ElementSTQz"]),
        ("_NewtypeWrapperAnyHashableBox", ["x", "x", "8RawValueSYQz"]),
    ])
    func constrainedTypes(typeName: String, spellings: [String]) throws {
        let library = try UpgradedLibrary(ArchivedSystem(version: "10.14.3").standardLibrary())
        let type = try #require(try library.types.first { try $0.typeContextDescriptorWrapper.typeContextDescriptor.name(in: library.context) == typeName })
        #expect(try library.constrainedTypeSpellings(of: type) == spellings)
    }

    @Test("Every image with Swift 4.2 metadata in macOS 10.14.3 can be read once rewritten")
    func everyImage() throws {
        let machOFiles = try ArchivedSystem(version: "10.14.3").machOFiles(withSection: "__swift4_types")
        #expect(machOFiles.count > 50)
        var report: [String] = []
        for (installPath, machOFile) in machOFiles {
            let library = try UpgradedLibrary(machOFile)
            var unreadableTypeCount = 0
            var typeNames: Set<String> = []
            for type in library.types {
                do {
                    // Readers keep the types of an image by name.
                    let typeName = try library.name(of: type)
                    #expect(typeNames.insert(typeName).inserted, "\(installPath) has two types called \(typeName)")
                    _ = try library.fields(of: type)
                    _ = try type.contextDescriptorWrapper.genericContext(in: library.context).map { _ in try library.requirements(of: type) }
                    if case .class(let classType) = type {
                        _ = try library.superclassName(of: classType)
                    }
                } catch {
                    unreadableTypeCount += 1
                    Issue.record("\(installPath): the type at \(type.contextDescriptorWrapper.contextDescriptor.offset) cannot be read: \(error)")
                }
            }
            #expect(!library.types.isEmpty, "\(installPath) has no types")
            // The one image without symbols for its mangled names.
            #expect(library.source.unrecordedFacts.contains(.enclosingTypes) == installPath.hasSuffix("/BusinessChat"), "\(installPath)")
            report.append("\(installPath): \(library.types.count) types, \(unreadableTypeCount) unreadable, \(library.source.skippedRecords.count) skipped")
            report += library.source.skippedRecords.map { "    \($0)" }
        }
        Swift.print(report.joined(separator: "\n"))
    }

    /// The names of the private types of an image without their
    /// discriminators, by the name each is declared with. Leaves out those a
    /// 4.2 file does not tell the surroundings of.
    private static func privateTypeNames(in machOFile: MachOFile) throws -> [String: Set<String>] {
        let context = machOFile.context
        var typeNames: [String: Set<String>] = [:]
        for type in try machOFile.swift.types {
            guard case .anonymous? = try type.contextDescriptorWrapper.parent(in: context)?.resolved else { continue }
            let node = try SymbolicDemangler.demangleContext(for: type.contextDescriptorWrapper, in: context)
            guard node.localTypeNaming != .positionBased || machOFile.upgradedSwiftMetadataSource == nil else { continue }
            let declaredName = try type.typeContextDescriptorWrapper.typeContextDescriptor.name(in: context)
            typeNames[declaredName, default: []].insert(node.print(using: .interfaceBuilderOnly))
        }
        return typeNames
    }

    /// The compiler of macOS 10.14.4 records what a private type is declared
    /// in, and most frameworks have the same types there.
    @Test("A private type found to be inside another is there in macOS 10.14.4 too")
    func enclosingTypes() throws {
        let currentFiles = try Dictionary(uniqueKeysWithValues: ArchivedSystem(version: "10.14.4").machOFiles(withSection: "__swift5_types").map { ($0.installPath, $0.machOFile) })
        var comparedTypeCount = 0
        for (installPath, machOFile) in try ArchivedSystem(version: "10.14.3").machOFiles(withSection: "__swift4_types") {
            guard let currentFile = currentFiles[installPath] else { continue }
            let currentNames = try Self.privateTypeNames(in: currentFile)
            for (declaredName, typeNames) in try Self.privateTypeNames(in: machOFile.upgradingSwiftMetadata()) {
                // Not every type is still there.
                guard let expectedNames = currentNames[declaredName] else { continue }
                #expect(typeNames.isSubset(of: expectedNames), "\(installPath): \(typeNames.sorted()) and \(expectedNames.sorted())")
                comparedTypeCount += typeNames.count
            }
        }
        #expect(comparedTypeCount > 400)
    }
}
