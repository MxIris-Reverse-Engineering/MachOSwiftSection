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
    func recoverMemberAccessLevels(using recovery: AccessLevelRecovery, mayExportEveryMethodBody: Bool = false) {
        if !allocators.isEmpty { recovery.fillAccessLevels(ofFunctions: &allocators, mayExportEveryMethodBody: mayExportEveryMethodBody) }
        if !constructors.isEmpty { recovery.fillAccessLevels(ofFunctions: &constructors, mayExportEveryMethodBody: mayExportEveryMethodBody) }
        if !functions.isEmpty { recovery.fillAccessLevels(ofFunctions: &functions, mayExportEveryMethodBody: mayExportEveryMethodBody) }
        if !staticFunctions.isEmpty { recovery.fillAccessLevels(ofFunctions: &staticFunctions, mayExportEveryMethodBody: mayExportEveryMethodBody) }
        if !variables.isEmpty { recovery.fillAccessLevels(ofVariables: &variables, mayExportEveryMethodBody: mayExportEveryMethodBody) }
        if !staticVariables.isEmpty { recovery.fillAccessLevels(ofVariables: &staticVariables, mayExportEveryMethodBody: mayExportEveryMethodBody) }
        if !subscripts.isEmpty { recovery.fillAccessLevels(ofSubscripts: &subscripts, mayExportEveryMethodBody: mayExportEveryMethodBody) }
        if !staticSubscripts.isEmpty { recovery.fillAccessLevels(ofSubscripts: &staticSubscripts, mayExportEveryMethodBody: mayExportEveryMethodBody) }
    }
}

extension AccessLevelRecovery {
    package func fillAccessLevels(ofFunctions functions: inout [FunctionDefinition], mayExportEveryMethodBody: Bool = false) {
        for index in functions.indices {
            let function = functions[index]
            let traits = MemberTraits(
                isOverride: function.isOverride,
                isObjC: function.objcMember != nil || function.attributes.contains(.objc),
                mayExportEveryMethodBody: mayExportEveryMethodBody
            )
            functions[index].accessLevel = accessLevel(ofMember: function.node, reachedThrough: [function.accessEntryPoint], traits: traits)?.level
        }
    }

    package func fillAccessLevels(ofVariables variables: inout [VariableDefinition], mayExportEveryMethodBody: Bool = false) {
        for index in variables.indices {
            let variable = variables[index]
            let answer = accessLevel(ofMember: variable.node, reachedThrough: variable.accessEntryPoints, traits: variable.accessTraits(mayExportEveryMethodBody: mayExportEveryMethodBody, attributes: variable.attributes))
            variables[index].accessLevel = answer?.level
            variables[index].setterAccessLevel = setterAccessLevel(ofPropertyAt: answer?.level, reachedThrough: variable.accessEntryPoints, isStoredVariable: false)
        }
    }

    func fillAccessLevels(ofSubscripts subscripts: inout [SubscriptDefinition], mayExportEveryMethodBody: Bool = false) {
        for index in subscripts.indices {
            let subscriptDefinition = subscripts[index]
            let answer = accessLevel(ofMember: subscriptDefinition.node, reachedThrough: subscriptDefinition.accessEntryPoints, traits: subscriptDefinition.accessTraits(mayExportEveryMethodBody: mayExportEveryMethodBody, attributes: subscriptDefinition.attributes))
            subscripts[index].accessLevel = answer?.level
            subscripts[index].setterAccessLevel = setterAccessLevel(ofPropertyAt: answer?.level, reachedThrough: subscriptDefinition.accessEntryPoints, isStoredVariable: false)
        }
    }

    /// `symbols` answers for the fields without accessors folded into them.
    func fillAccessLevels(ofStoredProperties fields: inout [FieldDefinition], symbols: StoredPropertySymbols?, mayExportEveryMethodBody: Bool) {
        for index in fields.indices where !fields[index].flags.contains(.isArtificial) {
            let field = fields[index]
            guard let node = field.accessors.first?.symbol.demangledNode else {
                guard let symbols else { continue }
                let (answer, hasNarrowerSetter) = accessLevel(ofStoredPropertyNamed: field.name, isVariable: field.flags.contains(.isVariable), in: symbols)
                fields[index].accessLevel = answer?.level
                fields[index].setterAccessLevel = hasNarrowerSetter ? .nonpublic : nil
                continue
            }
            let answer = accessLevel(ofMember: node, reachedThrough: field.accessEntryPoints, traits: field.accessTraits(mayExportEveryMethodBody: mayExportEveryMethodBody, attributes: field.attributes))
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
    fileprivate init(isOverride: Bool, isObjC: Bool, mayExportEveryMethodBody: Bool) {
        self = []
        guard isOverride || isObjC else { return }
        insert(.isReachedThroughAnotherDeclaration)
        if mayExportEveryMethodBody { insert(.bodyIsExportedRegardless) }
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

    fileprivate func accessTraits(mayExportEveryMethodBody: Bool, attributes: [SwiftAttribute]) -> AccessLevelRecovery.MemberTraits {
        .init(isOverride: isOverride, isObjC: objcMember != nil || attributes.contains(.objc), mayExportEveryMethodBody: mayExportEveryMethodBody)
    }
}
