import Demangling
import MachOSwiftSection
import SwiftInspection
import SwiftObjCInterop
@_spi(Internals) import SwiftSymbols

/// Fills in the access levels of members already built, from the symbols they
/// were built from (evolution proposal `access-level-recovery`).
///
/// Needs the members' `@objc` attributes and `override` verdicts, and must run
/// before `orderedMembers` is made, which copies the member values.
extension MutableDefinition {
    /// Writes only the lists that have members: a definition allocates its
    /// member storage on the first write.
    func recoverMemberAccessLevels(using recovery: AccessLevelRecovery, exportsEveryMethodBody: Bool = false) {
        if !allocators.isEmpty { recovery.fillAccessLevels(ofFunctions: &allocators, exportsEveryMethodBody: exportsEveryMethodBody) }
        if !constructors.isEmpty { recovery.fillAccessLevels(ofFunctions: &constructors, exportsEveryMethodBody: exportsEveryMethodBody) }
        if !functions.isEmpty { recovery.fillAccessLevels(ofFunctions: &functions, exportsEveryMethodBody: exportsEveryMethodBody) }
        if !staticFunctions.isEmpty { recovery.fillAccessLevels(ofFunctions: &staticFunctions, exportsEveryMethodBody: exportsEveryMethodBody) }
        if !variables.isEmpty { recovery.fillAccessLevels(ofVariables: &variables, exportsEveryMethodBody: exportsEveryMethodBody) }
        if !staticVariables.isEmpty { recovery.fillAccessLevels(ofVariables: &staticVariables, exportsEveryMethodBody: exportsEveryMethodBody) }
        if !subscripts.isEmpty { recovery.fillAccessLevels(ofSubscripts: &subscripts, exportsEveryMethodBody: exportsEveryMethodBody) }
        if !staticSubscripts.isEmpty { recovery.fillAccessLevels(ofSubscripts: &staticSubscripts, exportsEveryMethodBody: exportsEveryMethodBody) }
    }
}

extension AccessLevelRecovery {
    package func fillAccessLevels(ofFunctions functions: inout [FunctionDefinition], exportsEveryMethodBody: Bool = false) {
        for index in functions.indices {
            let function = functions[index]
            let traits = MemberTraits(
                isOverride: function.isOverride,
                isObjC: function.objcMember != nil || function.attributes.contains(.objc),
                exportsEveryMethodBody: exportsEveryMethodBody
            )
            functions[index].accessLevel = accessLevel(ofMember: function.node, reachedThrough: [function.accessEntryPoint], traits: traits)?.level
        }
    }

    package func fillAccessLevels(ofVariables variables: inout [VariableDefinition], exportsEveryMethodBody: Bool = false) {
        for index in variables.indices {
            let variable = variables[index]
            let answer = accessLevel(ofMember: variable.node, reachedThrough: variable.accessEntryPoints, traits: variable.accessTraits(exportsEveryMethodBody: exportsEveryMethodBody, attributes: variable.attributes))
            variables[index].accessLevel = answer?.level
            variables[index].setterAccessLevel = setterAccessLevel(ofPropertyAt: answer?.level, reachedThrough: variable.accessEntryPoints, isStoredVariable: false)
        }
    }

    func fillAccessLevels(ofSubscripts subscripts: inout [SubscriptDefinition], exportsEveryMethodBody: Bool = false) {
        for index in subscripts.indices {
            let subscriptDefinition = subscripts[index]
            let answer = accessLevel(ofMember: subscriptDefinition.node, reachedThrough: subscriptDefinition.accessEntryPoints, traits: subscriptDefinition.accessTraits(exportsEveryMethodBody: exportsEveryMethodBody, attributes: subscriptDefinition.attributes))
            subscripts[index].accessLevel = answer?.level
            subscripts[index].setterAccessLevel = setterAccessLevel(ofPropertyAt: answer?.level, reachedThrough: subscriptDefinition.accessEntryPoints, isStoredVariable: false)
        }
    }

    /// `symbolsByFieldName` is what the image kept of the stored properties
    /// apart from their accessors.
    func fillAccessLevels(ofStoredProperties fields: inout [FieldDefinition], symbolsByFieldName: [String: DemangledSymbol]) {
        for index in fields.indices where !fields[index].flags.contains(.isArtificial) {
            let field = fields[index]
            guard let node = field.accessors.first?.symbol.demangledNode else {
                fields[index].accessLevel = accessLevel(ofStoredPropertyWithoutAccessors: symbolsByFieldName[field.name])?.level
                continue
            }
            let answer = accessLevel(ofMember: node, reachedThrough: field.accessEntryPoints, traits: field.accessTraits(exportsEveryMethodBody: false, attributes: field.attributes))
            fields[index].accessLevel = answer?.level
            fields[index].setterAccessLevel = setterAccessLevel(ofPropertyAt: answer?.level, reachedThrough: field.accessEntryPoints, isStoredVariable: field.flags.contains(.isVariable))
        }
    }

    private func setterAccessLevel(ofPropertyAt level: RecoveredAccessLevel?, reachedThrough entryPoints: [EntryPoint], isStoredVariable: Bool) -> RecoveredAccessLevel? {
        guard level == .public, hasNarrowerSetter(propertyReachedThrough: entryPoints, isStoredVariable: isStoredVariable) else { return nil }
        return .nonpublic
    }
}

extension AccessLevelRecovery.MemberTraits {
    fileprivate init(isOverride: Bool, isObjC: Bool, exportsEveryMethodBody: Bool) {
        self = []
        if isOverride || isObjC { insert(.isReachedThroughAnotherDeclaration) }
        if isOverride, exportsEveryMethodBody { insert(.bodyIsExportedRegardless) }
    }
}

extension FunctionDefinition {
    var accessEntryPoint: AccessLevelRecovery.EntryPoint {
        .init(symbolName: symbol.name, introducesVTableSlot: methodDescriptor?.method != nil)
    }
}

extension AccessorRepresentable {
    var accessEntryPoints: [AccessLevelRecovery.EntryPoint] {
        accessors.map { .init(symbolName: $0.symbol.name, introducesVTableSlot: $0.methodDescriptor?.method != nil) }
    }

    fileprivate func accessTraits(exportsEveryMethodBody: Bool, attributes: [SwiftAttribute]) -> AccessLevelRecovery.MemberTraits {
        .init(isOverride: isOverride, isObjC: objcMember != nil || attributes.contains(.objc), exportsEveryMethodBody: exportsEveryMethodBody)
    }
}
