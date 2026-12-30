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

    @Test("Every image with Swift 4.2 metadata in macOS 10.14.3 can be read once rewritten")
    func everyImage() throws {
        let machOFiles = try ArchivedSystem(version: "10.14.3").machOFiles(withSection: "__swift4_types")
        #expect(machOFiles.count > 50)
        var report: [String] = []
        for (installPath, machOFile) in machOFiles {
            let library = try UpgradedLibrary(machOFile)
            var unreadableTypeCount = 0
            for type in library.types {
                do {
                    _ = try library.name(of: type)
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
            report.append("\(installPath): \(library.types.count) types, \(unreadableTypeCount) unreadable, \(library.source.skippedRecords.count) skipped")
            report += library.source.skippedRecords.map { "    \($0)" }
        }
        Swift.print(report.joined(separator: "\n"))
    }
}
