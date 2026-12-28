import Foundation
import MachOKit
import MachOSwiftSection
import Semantic
import SwiftSectionUtilities
import Dependencies
import Demangling
@_spi(Internals) import SwiftSymbols
@_spi(Internals) import SwiftInspection
import SwiftObjCInterop
import SwiftThunkAnalysis
import SwiftDeclarationRendering

/// Dumps an `@objc @implementation` class with everything the binary says
/// about it, ObjC side first: the class object's facts, the ivar list joined
/// with the Swift field-offset symbols, the method lists with their IMPs and
/// the Swift symbols found there, the property list, the protocol list, then
/// the Swift member symbols the way `ClassDumper` lists a class's. Nothing
/// is guessed: an IMP with no symbol prints as an address, an ivar with no
/// field-offset symbol prints its ObjC facts, and the Swift type only when the
/// Objective-C side gives it, saying which part did (evolution proposal
/// `objc-ivar-type-recovery`).
package struct ObjCImplementationClassDumper<MachO: MachOFieldLayoutRenderable>: NamedDumper {
    package typealias Dumped = ObjCImplementationClass

    package let dumped: Dumped

    package let configuration: DumperConfiguration

    package let machO: MachO

    @Dependency(\.swiftSymbolIndexStore)
    private var symbolIndexStore

    package init(_ dumped: Dumped, using configuration: DumperConfiguration, in machO: MachO) {
        self.dumped = dumped
        self.configuration = configuration
        self.machO = machO
    }

    private var facts: ObjCImplementationClassFacts { dumped.facts }

    /// The class's ObjC method table tied to its Swift members (evolution
    /// proposals `objc-ancestor-override-recovery` and
    /// `objc-member-selector-recovery`) — the ObjC method lines name the
    /// ancestor they override, the Swift member lines their selector.
    private var objcMemberTable: ObjCMemberTable? {
        ObjCMembers.table(forObjCClassNamed: facts.className, in: machO)
    }

    private var demangleResolver: DemangleResolver {
        configuration.demangleResolver
    }

    /// The symbol index files a `__C` class's extension members under the
    /// module-qualified interface name.
    private var interfaceNameString: String {
        "\(CImportedModuleNames.objectiveC).\(facts.className)"
    }

    package var name: SemanticString {
        get async throws {
            dumped.dumpedName
        }
    }

    package var declaration: SemanticString {
        get async throws {
            Keyword(.atObjc)
            Space()
            Keyword(.atImplementation)
            Space()
            if facts.evidence.isInferred {
                InlineComment(facts.evidence.description)
                Space()
            }
            Keyword(.extension)
            Space()
            try await name
        }
    }

    package var body: SemanticString {
        get async throws {
            try await declaration

            Space()

            Standard("{")

            BreakLine()
            Indent(level: 1)
            Comment("ObjC class \(facts.className): \(facts.superclassName ?? "<root>"), class_ro_t flags 0x\(String(facts.readOnlyDataFlags, radix: 16)), instanceStart \(facts.instanceStart), instanceSize \(facts.instanceSize)")
            BreakLine()
            Indent(level: 1)
            Comment("Evidence: \(facts.evidence.description)")
            if let implementingModuleName = facts.implementingModuleName {
                BreakLine()
                Indent(level: 1)
                Comment("Implemented in Swift module \(implementingModuleName)")
            }
            let objcMemberTable = objcMemberTable
            // The name-only third tier over the overriding methods the table
            // tied to no symbol. Always rendered — the comment names the
            // evidence, so a name-only tie reads as one.
            let inferredObjCMembers = ObjCMemberRendering.inferredOverrides(for: objcMemberTable, memberSymbols: memberSymbolsByKind.flatMap(\.symbols))
            if let hierarchy = objcMemberTable?.hierarchy, !hierarchy.ancestors.isEmpty {
                BreakLine()
                Indent(level: 1)
                Comment(ObjCMemberRendering.ancestorChainComment(for: hierarchy))
            }
            BreakLine()

            try await instanceVariables

            methods(facts.instanceMethods, title: "ObjC instance methods", selectorPrefix: "-", isClassMethod: false, memberTable: objcMemberTable, inferredMembers: inferredObjCMembers)

            methods(facts.classMethods, title: "ObjC class methods", selectorPrefix: "+", isClassMethod: true, memberTable: objcMemberTable, inferredMembers: inferredObjCMembers)

            properties

            protocols

            try await swiftMembers(memberTable: objcMemberTable, inferredMembers: inferredObjCMembers)

            Standard("}")
        }
    }

    @SemanticStringBuilder
    private var instanceVariables: SemanticString {
        get async throws {
        let accessLevelRecovery = configuration.printAccessLevel ? AccessLevelRecovery(in: machO) : nil
        for (offset, instanceVariable) in facts.instanceVariables.offsetEnumerated() {
            if offset.isStart {
                BreakLine()
                Indent(level: 1)
                InlineComment("Stored properties (ObjC ivars)")
            }
            BreakLine()
            if configuration.printFieldOffset {
                configuration.fieldOffsetComment(startOffset: instanceVariable.offset, endOffset: instanceVariable.offset + instanceVariable.size)
            }
            if let accessLevelRecovery {
                configuration.accessLevelComment(accessLevel(of: instanceVariable, using: accessLevelRecovery), indentationLevel: 1)
            }
            Indent(level: 1)
            let recoveredType = instanceVariable.swiftTypeNode == nil ? recoveredSwiftType(of: instanceVariable) : nil
            if let typeNode = instanceVariable.swiftTypeNode, let propertyName = instanceVariable.swiftPropertyName {
                // A `lazy var`'s storage prints under the property's name with
                // its storage type, as `ClassDumper` prints a Swift type's own
                // lazy field.
                if let lazyPropertyName = instanceVariable.lazyPropertyName {
                    Keyword(.lazy)
                    Space()
                    Keyword(.var)
                    Space()
                    MemberDeclaration(lazyPropertyName)
                } else {
                    Keyword(.var)
                    Space()
                    MemberDeclaration(propertyName)
                }
                Standard(":")
                Space()
                try await demangleResolver.resolve(for: typeNode.materialize())
            } else if let recoveredType {
                if recoveredType.isWeak {
                    Keyword(.weak)
                    Space()
                    Keyword(.var)
                } else {
                    Keyword(recoveredType.isReadOnly ? .let : .var)
                }
                Space()
                MemberDeclaration(instanceVariable.name)
                Standard(":")
                Space()
                try await demangleResolver.resolve(for: recoveredType.typeNode)
            } else {
                MemberDeclaration(instanceVariable.name.isEmpty ? "<unnamed ivar>" : instanceVariable.name)
            }
            Space()
            Comment(instanceVariableComment(for: instanceVariable, recoveredType: recoveredType))
            if offset.isEnd {
                BreakLine()
            }
        }
        }
    }

    /// The level of the stored property an ivar holds: by its accessors where
    /// the image has their symbols, as the interface tells it, and otherwise
    /// by the symbol of its field offset.
    private func accessLevel(of instanceVariable: ObjCImplementationClassFacts.InstanceVariable, using accessLevelRecovery: AccessLevelRecovery) -> AccessLevelRecovery.Answer {
        let propertyName = instanceVariable.lazyPropertyName ?? instanceVariable.swiftPropertyName ?? instanceVariable.name
        let accessors = symbolIndexStore.memberSymbols(of: .variable(inExtension: true, isStatic: false, isStorage: false), for: interfaceNameString, in: machO)
            .filter { $0.demangledNode.first(of: .variable)?.identifier == propertyName }
        if let node = accessors.first?.demangledNode,
           let answer = accessLevelRecovery.accessLevel(ofMember: node, reachedThrough: accessors.map(\.name), isReachedThroughAnotherDeclaration: instanceVariable.isObjCVisible) {
            return answer
        }
        return accessLevelRecovery.accessLevel(ofPropertyStoredIn: instanceVariable, in: machO)
    }

    /// The Swift type the Objective-C side gives an ivar with no
    /// field-offset symbol, as the interface prints it.
    private func recoveredSwiftType(of instanceVariable: ObjCImplementationClassFacts.InstanceVariable) -> ObjCInstanceVariableSwiftType? {
        guard !instanceVariable.name.isEmpty else { return nil }
        let objcProperty = facts.objcProperty(storedIn: instanceVariable, swiftPropertyName: instanceVariable.swiftPropertyName ?? instanceVariable.name)
        return ObjCInstanceVariableSwiftType(instanceVariable: instanceVariable, objcProperty: objcProperty, in: machO)
    }

    private func instanceVariableComment(for instanceVariable: ObjCImplementationClassFacts.InstanceVariable, recoveredType: ObjCInstanceVariableSwiftType?) -> String {
        var parts = ["offset 0x\(String(instanceVariable.offset, radix: 16))", "size \(instanceVariable.size)", "alignment \(instanceVariable.alignment)", "encoding \"\(instanceVariable.typeEncoding)\""]
        if !instanceVariable.name.isEmpty, instanceVariable.swiftPropertyName != nil, instanceVariable.name != instanceVariable.swiftPropertyName {
            parts.append("ivar \(instanceVariable.name)")
        }
        if let symbolName = instanceVariable.swiftFieldOffsetSymbolName {
            parts.append(symbolName)
        } else if let recoveredType {
            switch recoveredType.source {
            case .instanceVariableEncoding: parts.append("Swift type from the ObjC type encoding")
            case .objcProperty: parts.append("Swift type from the ObjC property")
            }
            if let alternativeNote = recoveredType.alternativeDeclarationNote(named: instanceVariable.name) {
                parts.append(alternativeNote)
            }
        } else {
            parts.append("Swift type not recoverable")
        }
        if !instanceVariable.isObjCVisible {
            parts.append("not exposed to ObjC")
        }
        return parts.joined(separator: ", ")
    }

    /// The class's Swift member symbols under the `__C`-qualified interface
    /// name, per member kind — the list the Swift member section prints and
    /// the name-only inference reads.
    private var memberSymbolsByKind: [(kind: SwiftSymbolIndexStore.MemberKind, symbols: [DemangledSymbol])] {
        SwiftSymbolIndexStore.MemberKind.allCases.map { kind in
            (kind: kind, symbols: symbolIndexStore.memberSymbols(of: kind, for: interfaceNameString, in: machO))
        }
    }

    @SemanticStringBuilder
    private func methods(_ methods: [ObjCImplementationClassFacts.Method], title: String, selectorPrefix: String, isClassMethod: Bool, memberTable: ObjCMemberTable?, inferredMembers: [String: ObjCMember]) -> SemanticString {
        for (offset, method) in methods.offsetEnumerated() {
            if offset.isStart {
                BreakLine()
                Indent(level: 1)
                InlineComment(title)
            }
            BreakLine()
            if configuration.printMemberAddress, let implementationOffset = method.implementationOffset {
                configuration.memberAddressComment(offset: implementationOffset, addressString: machO.addressString(forOffset: implementationOffset))
            }
            Indent(level: 1)
            FunctionDeclaration("\(selectorPrefix)[\(facts.className) \(method.selector)]")
            Space()
            let isInferred = inferredMembers.values.contains { $0.selector == method.selector && $0.isClassMethod == isClassMethod }
            let isUnattributed = !isInferred && (memberTable?.unattributedMethods.contains { $0.selector == method.selector && $0.isClassMethod == isClassMethod } ?? false)
            Comment(methodComment(for: method, overridden: memberTable?.hierarchy.ancestorDeclaring(selector: method.selector, isClassMethod: isClassMethod), isUnattributed: isUnattributed, isInferred: isInferred))
            if offset.isEnd {
                BreakLine()
            }
        }
    }

    private func methodComment(for method: ObjCImplementationClassFacts.Method, overridden ancestor: ObjCClassHierarchy.Ancestor?, isUnattributed: Bool, isInferred: Bool) -> String {
        var parts = ["types \"\(method.typeEncoding)\""]
        if let implementationOffset = method.implementationOffset {
            parts.append("imp 0x\(machO.addressString(forOffset: implementationOffset))")
        } else {
            parts.append("no imp")
        }
        if !method.implementationSymbolNames.isEmpty {
            parts.append(method.implementationSymbolNames.joined(separator: " / "))
        }
        if let ancestor {
            let ancestorName = ObjCMemberRendering.displayName(forClassNamed: ancestor.className)
            if isUnattributed {
                parts.append("overrides \(ancestorName) (no Swift member tied to this IMP)")
            } else if isInferred {
                parts.append("overrides \(ancestorName) (\(ObjCMember.Evidence.selectorName.description))")
            } else {
                parts.append("overrides \(ancestorName)")
            }
        } else if isUnattributed {
            parts.append("no Swift member tied to this IMP")
        }
        return parts.joined(separator: ", ")
    }

    @SemanticStringBuilder
    private var properties: SemanticString {
        for (offset, property) in facts.properties.offsetEnumerated() {
            if offset.isStart {
                BreakLine()
                Indent(level: 1)
                InlineComment("ObjC properties")
            }
            BreakLine()
            Indent(level: 1)
            MemberDeclaration(property.name)
            Space()
            Comment(property.attributes)
            if offset.isEnd {
                BreakLine()
            }
        }
    }

    @SemanticStringBuilder
    private var protocols: SemanticString {
        if !facts.protocolNames.isEmpty {
            BreakLine()
            Indent(level: 1)
            InlineComment("ObjC protocols")
            BreakLine()
            Indent(level: 1)
            Standard(facts.protocolNames.joined(separator: ", "))
            BreakLine()
        }
    }

    @SemanticStringBuilder
    private func swiftMembers(memberTable objcMemberTable: ObjCMemberTable?, inferredMembers: [String: ObjCMember]) async throws -> SemanticString {
        let accessLevelRecovery = configuration.printAccessLevel ? AccessLevelRecovery(in: machO) : nil
        for (kind, memberSymbols) in memberSymbolsByKind {
            for (offset, symbol) in memberSymbols.offsetEnumerated() {
                if offset.isStart {
                    BreakLine()
                    Indent(level: 1)
                    InlineComment("Swift " + kind.description)
                }
                BreakLine()
                // An Objective-C class reads no discriminator, so a private
                // member of its `@implementation` names its own file
                // (evolution proposal `private-declaration-source-files`).
                configuration.privateDeclarationSourceFileComments(for: [symbol.demangledNode], indentationLevel: configuration.indentation)
                if configuration.printMemberAddress {
                    configuration.memberAddressComment(offset: symbol.offset, addressString: machO.addressString(forOffset: symbol.offset))
                }
                if configuration.printExportStatus,
                   !symbolIndexStore.containsSymbol(named: symbol.name + "To", in: machO),
                   objcMemberTable?.member(forMemberSymbolNamed: symbol.name) == nil,
                   objcMemberTable?.member(forAllocatorSymbolNamed: symbol.name) == nil,
                   inferredMembers[symbol.name] == nil,
                   symbolIndexStore.isExportedIncludingDerivedSymbols(name: symbol.name, in: machO) == false {
                    configuration.exportStatusComment()
                }
                if let accessLevelRecovery {
                    let isObjC = symbolIndexStore.containsSymbol(named: symbol.name + "To", in: machO)
                        || objcMemberTable?.member(forMemberSymbolNamed: symbol.name) != nil
                        || objcMemberTable?.member(forAllocatorSymbolNamed: symbol.name) != nil
                        || inferredMembers[symbol.name] != nil
                    if let answer = accessLevelRecovery.accessLevel(ofMemberSymbol: symbol.demangledNode, named: symbol.name, isReachedThroughAnotherDeclaration: isObjC) {
                        configuration.accessLevelComment(answer, indentationLevel: configuration.indentation)
                    }
                }
                Indent(level: 1)
                try await demangleResolver.resolve(for: symbol.demangledNode)
                if let member = objcMemberTable?.member(forMemberSymbolNamed: symbol.name) ?? objcMemberTable?.member(forAllocatorSymbolNamed: symbol.name) ?? inferredMembers[symbol.name] {
                    Space()
                    Comment(ObjCMemberRendering.memberComment(for: member))
                }
                if offset.isEnd {
                    BreakLine()
                }
            }
        }
    }
}
