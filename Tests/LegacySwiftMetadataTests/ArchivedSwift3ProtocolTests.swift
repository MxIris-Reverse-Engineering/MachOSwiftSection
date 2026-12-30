import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
import SwiftDeclaration
import Testing

@Suite(.enabled(if: ArchivedSystem.isArchiveAvailable, "needs the archived macOS 10.12 to 10.15 files"))
struct ArchivedSwift3ProtocolTests {
    /// The metadata symbol of another image's type or class. Whether a reader
    /// has a name for it is not for the rewriting to decide.
    private static func isMetadataSymbol(_ symbolName: String) -> Bool {
        symbolName.hasPrefix("__TM") && !symbolName.hasPrefix("__TMn") || symbolName.hasPrefix("__T0") && symbolName.hasSuffix("N")
    }

    /// The expected numbers are counted in the files by other means. The
    /// images without a name for their witnesses are those stripped of local
    /// symbols.
    @Test("Every protocol and conformance of macOS 10.12 and 10.13 can be read once rewritten", arguments: [
        ("10.12.6", 88, 1070, []),
        ("10.13.6", 135, 2413, ["BusinessChat", "CoreKnowledge"]),
    ] as [(String, Int, Int, Set<String>)])
    func everyImage(version: String, expectedProtocolCount: Int, expectedConformanceCount: Int, expectedImagesWithoutWitnesses: Set<String>) throws {
        let machOFiles = try ArchivedSystem(version: version).machOFiles(withSection: "__swift2_proto")
        #expect(machOFiles.count == 21)
        var protocolCount = 0
        var conformanceCount = 0
        var imagesWithoutWitnesses: Set<String> = []
        var report: [String] = []
        for (installPath, machOFile) in machOFiles {
            let library = try UpgradedLibrary(machOFile)
            #expect(library.source.skippedRecords.isEmpty, "\(installPath)")
            if library.source.unrecordedFacts.contains(.conformanceWitnesses) {
                imagesWithoutWitnesses.insert(URL(fileURLWithPath: installPath).lastPathComponent)
            }

            // An image without any has no such section.
            let hasProtocols = library.machOFile.sections64.contains { $0.sectionName == "__swift5_protos" }
            var protocolNames: Set<String> = []
            for swiftProtocol in try hasProtocols ? library.protocols : [] {
                // Readers keep the protocols of an image by name.
                let name = try library.name(of: swiftProtocol)
                #expect(!protocolNames.contains(name), "\(installPath) has two protocols called \(name)")
                protocolNames.insert(name)
                _ = try library.signature(of: swiftProtocol)
                #expect(swiftProtocol.requirements.isEmpty)
            }
            protocolCount += protocolNames.count

            let conformances = try library.conformances
            conformanceCount += conformances.count
            var witnessCount = 0
            var conformanceKeys: Set<String> = []
            for conformance in conformances {
                let description = try library.description(of: conformance)
                #expect(!conformanceKeys.contains(description), "\(installPath) has \(description) twice")
                conformanceKeys.insert(description)
                #expect(!conformance.descriptor.layout.witnessTablePattern.isNull, "\(installPath): \(description) has no witness table")
                #expect(try conformance.protocolName(in: library.context) != nil, "\(installPath): nothing says what protocol \(description) is to")
                switch conformance.typeReference {
                case .indirectTypeDescriptor(.symbol(let symbol)?), .indirectObjCClass(.symbol(let symbol)?):
                    guard !Self.isMetadataSymbol(symbol.name) else { break }
                    fallthrough
                default:
                    #expect(try conformance.typeName(in: library.context) != nil, "\(installPath): nothing says what type \(description) is of")
                }
                witnessCount += conformance.resilientWitnesses.count
                #expect(try conformance.resilientWitnesses.allSatisfy { try $0.implementationAddress(in: library.context) != nil })
            }

            // With the names Swift 5 has, an associated type finds its
            // conformance.
            let hasAssociatedTypes = library.machOFile.sections64.contains { $0.sectionName == "__swift5_assocty" }
            for associatedType in try hasAssociatedTypes ? library.machOFile.swift.associatedTypes : [] {
                #expect(try associatedType.typeName(in: library.context) != nil, "\(installPath)")
                _ = try associatedType.protocolName(in: library.context)
                for record in associatedType.records {
                    _ = try library.print(record.substitutedTypeName(in: library.context))
                }
            }
            report.append("\(version)\(installPath): \(protocolNames.count) protocols, \(conformances.count) conformances, \(witnessCount) witnesses, \(library.source.skippedRecords.count) skipped")
            report += library.source.skippedRecords.map { "    \($0)" }
        }
        #expect(protocolCount == expectedProtocolCount)
        #expect(conformanceCount == expectedConformanceCount)
        #expect(imagesWithoutWitnesses == expectedImagesWithoutWitnesses)
        Swift.print(report.joined(separator: "\n"))
    }

    @Test("The standard library has all its conformances, and Collection refines Sequence")
    func standardLibrary() throws {
        let library = try UpgradedLibrary(ArchivedSystem(version: "10.13.6").standardLibrary())
        #expect(try library.conformances.count == 1272)
        #expect(library.source.skippedRecords.isEmpty)
        let collection = try library.protocol(named: "Swift.Collection")
        #expect(try library.signature(of: collection).contains("A: Swift.Sequence"))
        #expect(collection.protocolFlags.classConstraint == .any)
        #expect(try library.protocol(named: "Swift.Error").protocolFlags.specialProtocolKind == SpecialProtocolKind.error)
        #expect(try library.signature(of: library.protocol(named: "Swift._AnyIndexBox")) == ["A: AnyObject"])
        #expect(try library.conformanceDescriptions.contains("Swift.Array: Swift.Collection"))

        // Each associated type belongs to one of the conformances, and finds it
        // by the names of both.
        let conformanceKeys = try Set(library.conformances.map { conformance in
            try "\(conformance.typeName(in: library.context)?.name ?? ""): \(conformance.protocolName(in: library.context)?.name ?? "")"
        })
        let associatedTypes = try library.machOFile.swift.associatedTypes
        #expect(associatedTypes.count == 653)
        for associatedType in associatedTypes {
            let key = try "\(associatedType.typeName(in: library.context)?.name ?? ""): \(associatedType.protocolName(in: library.context).name)"
            #expect(conformanceKeys.contains(key), "\(key)")
        }
    }

    @Test("The protocols of Swift 3 have what they refine and are what they are")
    func standardLibraryOfSwift3() throws {
        let library = try UpgradedLibrary(ArchivedSystem(version: "10.12.6").standardLibrary())
        #expect(try library.conformances.count == 786)
        #expect(try library.signature(of: library.protocol(named: "Swift.Collection")).contains("A: Swift.Sequence"))
        // The name it had in the compiler this system was built with.
        #expect(try library.protocol(named: "Swift.ErrorProtocol").protocolFlags.specialProtocolKind == SpecialProtocolKind.error)
    }

    @Test("A protocol of an overlay refines the standard library's and an Objective-C one")
    func foundationProtocols() throws {
        let library = try UpgradedLibrary(ArchivedSystem(version: "10.13.6").machOFile(installedAt: "/System/Library/PrivateFrameworks/Swift/libswiftFoundation.dylib"))
        #expect(try library.signature(of: library.protocol(named: "Foundation.NSKeyValueObservingCustomization")) == ["A: NSObject"])
        #expect(try library.signature(of: library.protocol(named: "Foundation.ReferenceConvertible")).contains("A: __T0s8HashableMp"))
    }
}
