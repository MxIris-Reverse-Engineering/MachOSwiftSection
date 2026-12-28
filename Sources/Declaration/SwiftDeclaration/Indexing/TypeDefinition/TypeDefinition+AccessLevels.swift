import Demangling
import MachOSwiftSection
@_spi(Internals) import SwiftSymbols
import SwiftInspection

extension TypeDefinition {
    /// The access levels of the type's members and stored properties
    /// (evolution proposal `access-level-recovery`).
    ///
    /// Its position in `index(in:)` is that of the `final` recovery, for the
    /// same reasons: after everything that finds `@objc` and `override`, and
    /// before `orderedMembers` copies the members.
    func recoverAccessLevels(
        fields: inout [FieldDefinition],
        symbolIndexStore: SwiftSymbolIndexStore,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) {
        guard let recovery = AccessLevelRecovery(in: machO) else { return }

        let exportsEveryMethodBody: Bool
        if case .class = typeContextDescriptorWrapper {
            let accessorEntryPoints = (variables + staticVariables).flatMap(\.accessEntryPoints) + (subscripts + staticSubscripts).flatMap(\.accessEntryPoints) + fields.flatMap(\.accessEntryPoints)
            exportsEveryMethodBody = recovery.exportsEveryMethodBody(ofClassWithEntryPoints: (allocators + functions + staticFunctions).map(\.accessEntryPoint) + accessorEntryPoints)
        } else {
            exportsEveryMethodBody = false
        }
        recoverMemberAccessLevels(using: recovery, exportsEveryMethodBody: exportsEveryMethodBody)

        // An enum's fields are its cases, which take no access level.
        guard typeName.kind != .enum, !DescriptorExportVerdict.isPrivateOrLocal(typeName.node) else { return }
        var symbolsByFieldName: [String: DemangledSymbol] = [:]
        if fields.contains(where: \.accessors.isEmpty) {
            for symbol in symbolIndexStore.storedPropertySymbols(for: typeName.name, node: typeName.node, in: machO) {
                guard let fieldName = symbol.demangledNode.first(of: .variable)?.identifier else { continue }
                // The `read` accessor over the field offset, which a class
                // keeps for every property: the accessor's linkage is the
                // property's own.
                if symbolsByFieldName[fieldName] == nil || symbol.demangledNode.children.first?.kind != .fieldOffset {
                    symbolsByFieldName[fieldName] = symbol
                }
            }
        }
        recovery.fillAccessLevels(ofStoredProperties: &fields, symbolsByFieldName: symbolsByFieldName)
    }
}
