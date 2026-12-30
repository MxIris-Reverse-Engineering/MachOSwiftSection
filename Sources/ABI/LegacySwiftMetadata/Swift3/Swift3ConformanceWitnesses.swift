import MachOBase

/// The members implementing the conformances of a Swift 3.0 to 4.0 image, as
/// far as the file says.
///
/// Swift 5 has the witnesses of another image's protocol behind the
/// conformance, and readers name them by the symbols of the functions. The
/// ones of the image's own protocols are in the witness table alone, and no
/// reader names these. The old records have the table for either, and the
/// table nowhere says how long it is or what is in which place. So a witness is
/// what the symbol of a function in it says is one, and an image without these
/// symbols does not record its witnesses.
struct Swift3ConformanceWitnesses {
    struct Witnesses {
        fileprivate(set) var table: UInt64?
        /// The functions implementing another image's protocol, in the order
        /// of the table.
        fileprivate(set) var implementations: [UInt64] = []
        /// There are some, and none has a name.
        fileprivate(set) var isUnnamed = false
        /// Why some of them, or all, are missing.
        fileprivate(set) var problem: String?
    }

    private var witnessesByConformance: [UInt64: Witnesses] = [:]

    /// `swiftSymbols` are those the image defines, which `symbolTable` has too.
    init(conformanceRecords: [Swift3ConformanceRecord], swiftSymbols: [SymbolTableRewriter.Symbol], symbolTable: SymbolTableRewriter, image: LegacyImage) {
        for conformanceRecord in conformanceRecords {
            var witnesses = Witnesses()
            do {
                witnesses.table = try conformanceRecord.witnessTableAddress(in: image)
            } catch {
                witnesses.problem = "the conformance is kept without its witness table: \(SkippedRecordList.reason(of: error))"
            }
            witnessesByConformance[conformanceRecord.address] = witnesses
        }

        // Whatever comes next in the file ends a table.
        let tables = witnessesByConformance.values.compactMap(\.table)
        let boundaries = Set(swiftSymbols.map(\.address)).union(tables).sorted()
        let nextBoundaries = Dictionary(uniqueKeysWithValues: zip(boundaries, boundaries.dropFirst()))

        var functionsByConformance: [(conformance: UInt64, functions: [UInt64])] = []
        for conformanceRecord in conformanceRecords {
            guard case .external? = try? conformanceRecord.protocolReference(in: image),
                  let table = witnessesByConformance[conformanceRecord.address]?.table
            else { continue }
            do {
                let functions = try Self.targets(inTableAt: table, before: nextBoundaries[table], in: image)
                functionsByConformance.append((conformance: conformanceRecord.address, functions: functions))
            } catch {
                witnessesByConformance[conformanceRecord.address]?.problem = "the conformance is kept without its witnesses of another image's protocol: \(SkippedRecordList.reason(of: error))"
            }
        }

        let symbols = symbolTable.symbols(at: Set(functionsByConformance.flatMap(\.functions)))
        let codeSection = image.section(named: "__text")
        for (conformance, functions) in functionsByConformance {
            let implementations = functions.filter { function in
                symbols[function]?.contains { Self.isWitness($0.name) } == true
            }
            // Behind the end of a table nothing marks, there can be anything:
            // what has no name counts in a table without any name at all.
            let hasNamelessFunction = functions.contains { function in
                guard symbols[function] == nil, let codeSection, function >= codeSection.address else { return false }
                return function - codeSection.address < codeSection.size
            }
            witnessesByConformance[conformance]?.implementations = implementations
            witnessesByConformance[conformance]?.isUnnamed = implementations.isEmpty && hasNamelessFunction
        }
    }

    func witnesses(of conformanceRecord: Swift3ConformanceRecord) -> Witnesses {
        witnessesByConformance[conformanceRecord.address] ?? Witnesses()
    }

    /// Where the pointers of the witness table lead in this image: to
    /// witnesses, and to the functions and tables for associated types and
    /// for the protocols refined.
    ///
    /// The table ends at `boundary`, or before the first word that is neither
    /// a pointer nor null: the runtime fills in some, and these are null here.
    private static func targets(inTableAt table: UInt64, before boundary: UInt64?, in image: LegacyImage) throws -> [UInt64] {
        guard let section = image.sections.first(where: { table >= $0.address && table - $0.address < $0.size }) else {
            throw UnreadableRecordError(reason: "the witness table at \(table.hexadecimalDescription) is in no section")
        }
        let slotSize = MemoryLayout<UInt64>.size
        let sizeInSection = section.size - (table - section.address)
        let size = boundary.map { min($0 - table, sizeInSection) } ?? sizeInSection
        var targets: [UInt64] = []
        for slot in try image.recordAddresses(at: table, count: Int(clamping: size) / slotSize, stride: slotSize) {
            if image.isRebased(at: slot) {
                guard case .address(let target)? = try? image.pointerSlot(at: slot) else { break }
                targets.append(target)
            } else if image.boundSymbolName(at: slot) == nil, try image.uint64(at: slot) != 0 {
                break
            }
        }
        return targets
    }

    /// Whether the symbol is the one of a witness: `_TTW` in front of it in
    /// 3.x, and `TW` behind it in 4.0.
    private static func isWitness(_ symbolName: String) -> Bool {
        symbolName.hasPrefix("__TTW") || symbolName.hasPrefix("__T0") && symbolName.hasSuffix("TW")
    }
}
