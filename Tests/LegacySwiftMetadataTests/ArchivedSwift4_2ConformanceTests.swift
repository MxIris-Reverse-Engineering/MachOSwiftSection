import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
import SwiftDeclaration
import Testing

@Suite(.enabled(if: ArchivedSystem.isArchiveAvailable, "needs the archived macOS 10.12 to 10.15 files"))
struct ArchivedSwift4_2ConformanceTests {
    private static let system = ArchivedSystem(version: "10.14.3")

    @Test("Every protocol of the largest libraries of macOS 10.14.3 can be read once rewritten", arguments: [
        ("/System/Library/PrivateFrameworks/Swift/libswiftCore.dylib", 104),
        ("/System/iOSSupport/System/Library/PrivateFrameworks/News/Tea.framework/Versions/A/Tea", 266),
    ])
    func protocols(installPath: String, protocolCount: Int) throws {
        let library = try UpgradedLibrary(Self.system.machOFile(installedAt: installPath))
        let protocols = try library.protocols
        #expect(protocols.count == protocolCount)
        for swiftProtocol in protocols {
            let name = try library.name(of: swiftProtocol)
            _ = try library.signature(of: swiftProtocol)
            #expect(swiftProtocol.requirements.allSatisfy { $0.flags.kind != nil }, "\(name) has a requirement of an unknown kind")
            let associatedTypeCount = swiftProtocol.requirements.count { $0.flags.kind == .associatedTypeAccessFunction }
            #expect(try swiftProtocol.descriptor.associatedTypes(in: library.context).count == associatedTypeCount, "\(name) has associated types without a name")
        }
        report(library, of: installPath, in: "__swift4_protos")
    }

    @Test("Collection refines Sequence, and Error is what it is")
    func standardLibraryProtocols() throws {
        let library = try UpgradedLibrary(Self.system.standardLibrary())
        let collection = try library.protocol(named: "Swift.Collection")
        #expect(try library.signature(of: collection) == ["A: Swift.Sequence"])
        #expect(collection.protocolFlags.isResilient)
        #expect(collection.protocolFlags.classConstraint == .any)
        #expect(try library.protocol(named: "Swift.Error").protocolFlags.specialProtocolKind == SpecialProtocolKind.error)
    }

    @Test("The witness table of every conformance in macOS 10.14.3 is found")
    func everyConformance() throws {
        let machOFiles = try Self.system.machOFiles(withSection: "__swift4_proto")
        #expect(machOFiles.count == 50)
        var listedFunctionCount = 0
        for (installPath, machOFile) in machOFiles {
            let image = try LegacyImage(machOFile)
            var listedConformances: Set<UInt64> = []
            for recordAddress in try image.recordAddresses(inSection: "__swift4_proto", stride: 4) {
                let address = try #require(try image.relativeTarget(at: recordAddress))
                listedConformances.insert(address)
                let fields = RecordFields<Swift4_2Layout.ProtocolConformanceDescriptor>(at: address)
                let flags = try Swift4_2ConformanceFlags(rawValue: image.uint32(at: fields.address(of: \.flags)))
                guard flags.witnessTableReferenceKind != 0 else { continue }
                listedFunctionCount += 1
                let functionAddress = try #require(try image.relativeTarget(at: fields.address(of: \.witnessTableOrAccessFunction)))
                #expect(try Swift4_2WitnessTableAccessor(functionAt: functionAddress, in: image) != nil, "\(installPath): the function at \(functionAddress.hexadecimalDescription) is not understood")
            }

            let library = try UpgradedLibrary(machOFile)
            let conformances = try library.conformances
            #expect(conformances.count == listedConformances.count, "\(installPath) has lost conformances")
            #expect(!library.source.unrecordedFacts.contains(.conformanceWitnesses), "\(installPath)")
            #expect(!library.source.unrecordedFacts.contains(.associatedTypeWitnesses), "\(installPath)")
            for conformance in conformances {
                let description = try library.description(of: conformance)
                _ = try library.descriptions(of: conformance.conditionalRequirements)
                // The indexer drops a conformance without either.
                #expect(try conformance.typeName(in: library.context) != nil, "\(installPath): nothing says what type \(description) is of")
                #expect(try conformance.protocolName(in: library.context) != nil, "\(installPath): nothing says what protocol \(description) is to")
                #expect(!conformance.descriptor.layout.witnessTablePattern.isNull, "\(installPath): \(description) has no witness table")
                let witnessedConformance = try conformance.witnessTablePattern?.descriptor.resolve(in: library.context)
                #expect(witnessedConformance?.offset == conformance.descriptor.offset, "\(installPath): the witness table of \(description) is another's")
                for resilientWitness in conformance.resilientWitnesses {
                    let requirement = try resilientWitness.requirement(in: library.context)?.symbol
                    #expect(requirement?.name.hasSuffix("Tj") == true, "\(installPath): \(description) has a witness of nothing")
                }
            }
            report(library, of: installPath, in: "__swift4_proto")
        }
        #expect(listedFunctionCount == 6932)
    }

    /// Nothing is left out of these files, or it is printed.
    private func report(_ library: UpgradedLibrary, of installPath: String, in section: String) {
        let skippedRecords = library.source.skippedRecords.filter { $0.section == section }
        #expect(skippedRecords.isEmpty, "\(installPath)")
        if !skippedRecords.isEmpty {
            Swift.print(([installPath] + skippedRecords.map { "    \($0)" }).joined(separator: "\n"))
        }
    }
}
