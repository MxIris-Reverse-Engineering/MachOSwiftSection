import MachOKit
import MachOSwiftSection

/// Gives the requirements of resilient protocols the names Swift 5 has on
/// their records.
///
/// Swift 5 puts the symbol of a requirement, `…Tq`, on its record. 4.2 has no
/// such symbol; there the record refers to the function that calls the
/// requirement, and its name is the same with `…Tj` at the end. Only a
/// resilient protocol has these functions: the requirements of any other have
/// no name in the file.
struct Swift4_2RequirementSymbols {
    private static let dispatchThunkSuffix = "Tj"
    private static let methodDescriptorSuffix = "Tq"

    let image: LegacyImage

    /// The symbols for the new records of `dispatchThunks`, in that order. As
    /// many of them are exported as of the functions.
    ///
    /// Where a function has the names of several requirements, or several
    /// requirements refer to one function, nothing tells which is whose, and
    /// they get none.
    func symbols(for dispatchThunks: [(requirement: UInt64, dispatchThunk: UInt64)], namedIn symbolTable: SymbolTableRewriter) throws -> [SymbolTableRewriter.Symbol] {
        let requirementCounts = Dictionary(dispatchThunks.map { ($0.dispatchThunk, 1) }, uniquingKeysWith: +)
        let symbolsByAddress = symbolTable.symbols(at: Set(requirementCounts.keys))
        return try dispatchThunks.compactMap { requirement, dispatchThunk in
            let thunkSymbols = symbolsByAddress[dispatchThunk, default: []].filter { $0.name.hasSuffix(Self.dispatchThunkSuffix) }
            guard thunkSymbols.count == 1, let thunkSymbol = thunkSymbols.first, requirementCounts[dispatchThunk] == 1 else { return nil }
            let kind = try image.record(ProtocolRequirement.self, at: requirement).flags.kind
            return SymbolTableRewriter.Symbol(
                name: Self.requirementName(forThunkNamed: thunkSymbol.name, kind: kind),
                address: requirement,
                isExported: thunkSymbol.isExported
            )
        }
    }

    /// `kind` is the one the new record has.
    ///
    /// The record of a `materializeForSet` is one of a `modify` accessor now,
    /// and has to be named as one: a reader that finds a property's symbol to
    /// be of no accessor it knows takes the property for a stored one. The two
    /// names differ in one letter, after the `v` of a property or the `i` of a
    /// subscript and before the `Z` of a static one.
    private static func requirementName(forThunkNamed thunkName: String, kind: ProtocolRequirementKind?) -> String {
        let memberName = thunkName.dropLast(dispatchThunkSuffix.count)
        let staticSuffix = memberName.hasSuffix("Z") ? "Z" : ""
        let accessorName = memberName.dropLast(staticSuffix.count)
        guard kind == .modifyCoroutine, accessorName.hasSuffix("vm") || accessorName.hasSuffix("im") else {
            return "\(memberName)\(methodDescriptorSuffix)"
        }
        return "\(accessorName.dropLast())M\(staticSuffix)\(methodDescriptorSuffix)"
    }
}
