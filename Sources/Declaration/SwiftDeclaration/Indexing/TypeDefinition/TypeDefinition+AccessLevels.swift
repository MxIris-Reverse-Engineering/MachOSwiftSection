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
        guard var recovery = AccessLevelRecovery(in: machO) else { return }
        // A specialization goes by its arguments, which no symbol does; what
        // the generic type's symbols say of a member holds for it.
        let declaredTypeName = isSpecialized ? (try? typeContextDescriptorWrapper.typeName(in: machO.context)) ?? typeName : typeName
        if case .class = typeContextDescriptorWrapper {
            let storedPropertyAccessorNames = fields.flatMap(\.accessorSymbolNames)
            recovery = recovery.forMembers(
                ofClassNamed: declaredTypeName.node,
                methodDescriptors: dispatchLookups.methodDescriptors,
                memberSymbolNames: {
                    (allocators + functions + staticFunctions).map(\.symbol.name)
                        + (variables + staticVariables).flatMap(\.accessorSymbolNames)
                        + (subscripts + staticSubscripts).flatMap(\.accessorSymbolNames)
                        + storedPropertyAccessorNames
                },
                in: machO
            )
        }
        recoverMemberAccessLevels(using: recovery)

        // An enum's fields are its cases, which take no access level.
        let descriptor = typeContextDescriptorWrapper.typeContextDescriptor
        guard typeName.kind != .enum else { return }
        switch AccessLevelRecovery.storedPropertyScope(of: descriptor, named: typeName.node, in: machO) {
        case .importedFromC:
            return
        case .enclosingDeclaration:
            for index in fields.indices where !fields[index].flags.contains(.isArtificial) {
                fields[index].accessLevel = .limitedByEnclosingDeclaration
            }
            return
        case .ownSymbols:
            break
        }
        var storedPropertySymbols: StoredPropertySymbols?
        if fields.contains(where: \.accessors.isEmpty) {
            storedPropertySymbols = StoredPropertySymbols(
                ofTypeNamed: declaredTypeName.name,
                node: declaredTypeName.node,
                vtableSlotMembers: dispatchLookups.vtableSlotMembers,
                in: machO
            )
        }
        recovery.fillAccessLevels(ofStoredProperties: &fields, symbols: storedPropertySymbols)
    }
}
