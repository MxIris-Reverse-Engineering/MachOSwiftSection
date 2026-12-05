import Foundation
import MachOFoundation
@testable import MachOSwiftSection

/// Reads every record of the SymbolTestsCore fixture the ABI layer offers,
/// as ``ABIRecord``s, through one reader.
///
/// Each family starts from one of the image-wide lists of `machO.swift`; a
/// `describe(_:)` per model type reads each of that type's public members
/// into a field (the coverage check reads those functions to know which
/// members the walk covers, see `WalkerCoverageScanner`). The same walk over
/// the file and over the loaded image must give equal records.
///
/// Describers live in `Describers/`, one file per directory of
/// `Sources/ABI/MachOSwiftSection/Models/`, and the families' entry points in
/// `Families/`, one file per family.
package struct ABIRecordWalker<MachO: MachOSwiftSectionRepresentableWithCache> {
    package let machO: MachO
    package let context: MachOContext<MachO>
    private let recordStartCollector = ABIRecordStartCollector()

    package init(machO: MachO) {
        self.machO = machO
        self.context = machO.context
    }

    /// Where the walk found each record of a section whose records carry no
    /// symbol, by section name — the symbolizer's input.
    package var recordStarts: [String: [Int]] {
        recordStartCollector.starts
    }

    /// Notes that a record of `section` starts at `offset`. Describers of
    /// records in sections without symbols of their own (`__swift5_capture`,
    /// `__swift5_acfuncs`, `__swift5_mpenum`, `__swift5_types`,
    /// `__swift5_protos`, `__swift5_proto`, `__swift5_assocty`, …) call it.
    package func noteRecordStart(_ offset: Int, inSection section: String) {
        recordStartCollector.note(offset, inSection: section)
    }

    package func walk(_ family: ABIRecordFamily) -> [ABIRecord] {
        switch family {
        case .contextDescriptors: return walkContextDescriptors()
        case .protocols: return walkProtocols()
        case .protocolConformances: return walkProtocolConformances()
        case .associatedTypes: return walkAssociatedTypes()
        case .builtinTypes: return walkBuiltinTypes()
        case .fieldDescriptors: return walkFieldDescriptors()
        case .captureDescriptors: return walkCaptureDescriptors()
        case .multiPayloadEnums: return walkMultiPayloadEnums()
        case .accessibleFunctions: return walkAccessibleFunctions()
        case .symbolNamedRecords: return walkSymbolNamedRecords()
        case .runtimeMetadata: return walkRuntimeMetadata()
        }
    }

    /// Describes each root of a family; a list that cannot be read becomes
    /// one failure record instead of an empty family.
    package func describeEach<Root>(_ list: () throws -> [Root], _ describe: (Root) -> ABIRecord) -> [ABIRecord] {
        do {
            return try list().map(describe)
        } catch {
            return [ABIRecord(kind: "failure", position: nil, fields: [ABIRecordField(name: "list", value: .failure(String(describing: error)))])]
        }
    }
}

/// The record starts one walk saw. A class so that a walker's describers,
/// which take the walker by value, add to one collection.
final class ABIRecordStartCollector {
    private(set) var starts: [String: [Int]] = [:]

    func note(_ offset: Int, inSection section: String) {
        starts[section, default: []].append(offset)
    }
}
