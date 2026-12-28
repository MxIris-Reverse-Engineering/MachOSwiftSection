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
        dispatchLookups: ClassDispatchLookups,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) {
        guard let recovery = AccessLevelRecovery(in: machO) else { return }

        let mayExportEveryMethodBody: Bool
        if case .class = typeContextDescriptorWrapper {
            let accessorEntryPoints = (variables + staticVariables).flatMap(\.accessEntryPoints) + (subscripts + staticSubscripts).flatMap(\.accessEntryPoints) + fields.flatMap(\.accessEntryPoints)
            mayExportEveryMethodBody = recovery.mayExportEveryMethodBody(ofClassWithEntryPoints: (allocators + functions + staticFunctions).map(\.accessEntryPoint) + accessorEntryPoints)
        } else {
            mayExportEveryMethodBody = false
        }
        recoverMemberAccessLevels(using: recovery, mayExportEveryMethodBody: mayExportEveryMethodBody)

        // An enum's fields are its cases, which take no access level.
        let descriptor = typeContextDescriptorWrapper.typeContextDescriptor
        guard typeName.kind != .enum, !AccessLevelRecovery.leavesMembersUnjudged(in: descriptor, named: typeName.node, in: machO) else { return }
        var storedPropertySymbols: StoredPropertySymbols?
        if fields.contains(where: \.accessors.isEmpty) {
            // A specialization goes by its arguments, which no symbol does;
            // what the generic type's symbols say of a property holds for it.
            let declaredTypeName = isSpecialized ? (try? typeContextDescriptorWrapper.typeName(in: machO.context)) ?? typeName : typeName
            storedPropertySymbols = StoredPropertySymbols(
                ofTypeNamed: declaredTypeName.name,
                node: declaredTypeName.node,
                introducesVTableSlot: { dispatchLookups.implementationOffsetDescriptorLookup[$0.offset]?.method != nil },
                in: machO
            )
        }
        recovery.fillAccessLevels(ofStoredProperties: &fields, symbols: storedPropertySymbols, mayExportEveryMethodBody: mayExportEveryMethodBody)
    }
}
