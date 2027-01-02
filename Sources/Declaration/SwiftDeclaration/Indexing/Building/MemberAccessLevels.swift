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
    func recoverMemberAccessLevels(using recovery: AccessLevelRecovery) {
        if !allocators.isEmpty { recovery.fillAccessLevels(ofFunctions: &allocators) }
        if !constructors.isEmpty { recovery.fillAccessLevels(ofFunctions: &constructors) }
        if !functions.isEmpty { recovery.fillAccessLevels(ofFunctions: &functions) }
        if !staticFunctions.isEmpty { recovery.fillAccessLevels(ofFunctions: &staticFunctions) }
        if !variables.isEmpty { recovery.fillAccessLevels(ofVariables: &variables) }
        if !staticVariables.isEmpty { recovery.fillAccessLevels(ofVariables: &staticVariables) }
        if !subscripts.isEmpty { recovery.fillAccessLevels(ofSubscripts: &subscripts) }
        if !staticSubscripts.isEmpty { recovery.fillAccessLevels(ofSubscripts: &staticSubscripts) }
    }

    /// Gives every member the same level. Writes only the lists that have
    /// members, as ``recoverMemberAccessLevels(using:)`` does, and each once.
    func setMemberAccessLevels(to accessLevel: RecoveredAccessLevel) {
        func setAccessLevels<Member>(of members: inout [Member], at accessLevelKeyPath: WritableKeyPath<Member, RecoveredAccessLevel?>) {
            for index in members.indices { members[index][keyPath: accessLevelKeyPath] = accessLevel }
        }
        if !allocators.isEmpty { setAccessLevels(of: &allocators, at: \.accessLevel) }
        if !constructors.isEmpty { setAccessLevels(of: &constructors, at: \.accessLevel) }
        if !functions.isEmpty { setAccessLevels(of: &functions, at: \.accessLevel) }
        if !staticFunctions.isEmpty { setAccessLevels(of: &staticFunctions, at: \.accessLevel) }
        if !variables.isEmpty { setAccessLevels(of: &variables, at: \.accessLevel) }
        if !staticVariables.isEmpty { setAccessLevels(of: &staticVariables, at: \.accessLevel) }
        if !subscripts.isEmpty { setAccessLevels(of: &subscripts, at: \.accessLevel) }
        if !staticSubscripts.isEmpty { setAccessLevels(of: &staticSubscripts, at: \.accessLevel) }
    }
}

extension AccessLevelRecovery {
    package func fillAccessLevels(ofFunctions functions: inout [FunctionDefinition]) {
        for index in functions.indices {
            let function = functions[index]
            functions[index].accessLevel = accessLevel(
                ofMember: function.node,
                reachedThrough: [function.symbol.name],
                isReachedThroughAnotherDeclaration: isOnlyReachedAsOverride(function.isOverride || function.isPossibleOverride, [function.symbol.name]) || function.objcMember != nil || function.attributes.contains(.objc)
            )?.level
        }
    }

    package func fillAccessLevels(ofVariables variables: inout [VariableDefinition]) {
        for index in variables.indices {
            let variable = variables[index]
            let answer = accessLevel(ofMember: variable.node, reachedThrough: variable.accessorSymbolNames, isReachedThroughAnotherDeclaration: isReachedThroughAnotherDeclaration(variable, attributes: variable.attributes))
            variables[index].accessLevel = answer?.level
            variables[index].setterAccessLevel = setterAccessLevel(of: variable.node, at: answer?.level, reachedThrough: variable.accessorSymbolNames, isStoredVariable: false)
        }
    }

    func fillAccessLevels(ofSubscripts subscripts: inout [SubscriptDefinition]) {
        for index in subscripts.indices {
            let subscriptDefinition = subscripts[index]
            let answer = accessLevel(ofMember: subscriptDefinition.node, reachedThrough: subscriptDefinition.accessorSymbolNames, isReachedThroughAnotherDeclaration: isReachedThroughAnotherDeclaration(subscriptDefinition, attributes: subscriptDefinition.attributes))
            subscripts[index].accessLevel = answer?.level
            subscripts[index].setterAccessLevel = setterAccessLevel(of: subscriptDefinition.node, at: answer?.level, reachedThrough: subscriptDefinition.accessorSymbolNames, isStoredVariable: false)
        }
    }

    /// `symbols` answers for the fields without accessors folded into them.
    func fillAccessLevels(ofStoredProperties fields: inout [FieldDefinition], symbols: StoredPropertySymbols?) {
        for index in fields.indices where !fields[index].flags.contains(.isArtificial) {
            let field = fields[index]
            guard let node = field.accessors.first?.symbol.demangledNode else {
                guard let symbols else { continue }
                let (answer, hasNarrowerSetter) = accessLevel(ofStoredPropertyNamed: field.name, isVariable: field.flags.contains(.isVariable), in: symbols)
                fields[index].accessLevel = answer?.level
                fields[index].setterAccessLevel = hasNarrowerSetter ? .nonpublic : nil
                continue
            }
            let answer = accessLevel(ofMember: node, reachedThrough: field.accessorSymbolNames, isReachedThroughAnotherDeclaration: isReachedThroughAnotherDeclaration(field, attributes: field.attributes))
            fields[index].accessLevel = answer?.level
            fields[index].setterAccessLevel = setterAccessLevel(of: node, at: answer?.level, reachedThrough: field.accessorSymbolNames, isStoredVariable: field.flags.contains(.isVariable))
        }
    }

    private func isReachedThroughAnotherDeclaration(_ member: some AccessorRepresentable, attributes: [SwiftAttribute]) -> Bool {
        isOnlyReachedAsOverride(member.isOverride || member.isPossibleOverride, member.accessorSymbolNames) || member.objcMember != nil || attributes.contains(.objc)
    }

    private func isOnlyReachedAsOverride(_ isOverride: Bool, _ symbolNames: [String]) -> Bool {
        isOverride && !haveVTableEntriesOfTheirOwn(symbolNames)
    }

    private func setterAccessLevel(of node: NodeReference, at level: RecoveredAccessLevel?, reachedThrough symbolNames: [String], isStoredVariable: Bool) -> RecoveredAccessLevel? {
        guard level == .public, hasNarrowerSetter(ofProperty: node, reachedThrough: symbolNames, isStoredVariable: isStoredVariable) else { return nil }
        return .nonpublic
    }
}

extension AccessorRepresentable {
    var accessorSymbolNames: [String] {
        accessors.map(\.symbol.name)
    }
}
