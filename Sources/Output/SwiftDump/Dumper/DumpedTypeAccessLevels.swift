import MachOKit
import MachOSwiftSection
import Semantic
@_spi(Internals) import Demangling
@_spi(Internals) import SwiftSymbols
@_spi(Internals) import SwiftInspection
import SwiftDeclarationRendering

/// The access levels the dump writes for one type (evolution proposal
/// `access-level-recovery`): its own, its fields' and its member symbols'.
/// Made only when the configuration asks for them.
struct DumpedTypeAccessLevels {
    /// What a class knows of a member that its symbol does not say.
    struct ClassMemberFacts {
        /// The implementations of the class's `override`s.
        var overrideSymbolNames: Set<String> = []

        /// The implementations of the vtable slots the class introduces,
        /// where the address names one function alone.
        var vtableSlotSymbolNames: Set<String> = []

        /// Whether the member is an entry of the class's ObjC method table.
        var isObjC: (_ symbolName: String) -> Bool = { _ in false }
    }

    private let recovery: AccessLevelRecovery
    private let typeAnswer: AccessLevelRecovery.Answer?
    private let accessorsByFieldName: [String: [DemangledSymbol]]
    private let storedPropertySymbolsByFieldName: [String: DemangledSymbol]
    private let isEnclosedByPrivateOrLocalDeclaration: Bool
    private let classMemberFacts: ClassMemberFacts
    private let exportsEveryMethodBody: Bool

    /// `nil` when the configuration does not ask, or the type has no name to
    /// look its symbols up by.
    init?(
        of descriptor: some TypeContextDescriptorProtocol,
        named contextNode: Node?,
        interfaceName: String,
        classMemberFacts: ClassMemberFacts = ClassMemberFacts(),
        configuration: DumperConfiguration,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) {
        guard configuration.printAccessLevel, let contextNode, let recovery = AccessLevelRecovery(in: machO) else { return nil }
        self.recovery = recovery
        self.classMemberFacts = classMemberFacts

        let nameNode = InternedNodeReferenceCache.shared.reference(interning: contextNode, in: machO)
        let verdict = DescriptorExportVerdict.resolve(descriptor: descriptor, nameNode: nameNode, descriptorKind: .nominalTypeDescriptor, in: machO)
        self.typeAnswer = recovery.accessLevel(of: descriptor, named: nameNode, verdict: verdict, in: machO)
        self.isEnclosedByPrivateOrLocalDeclaration = DescriptorExportVerdict.isPrivateOrLocal(nameNode)

        let symbolIndexStore = SwiftSymbolIndexStore.shared
        let accessors = symbolIndexStore.memberSymbols(of: .variable(inExtension: false, isStatic: false, isStorage: false), for: interfaceName, node: contextNode, in: machO)
        self.accessorsByFieldName = Dictionary(grouping: accessors) { $0.demangledNode.first(of: .variable)?.identifier ?? "" }
        self.storedPropertySymbolsByFieldName = AccessLevelRecovery.storedPropertySymbolsByName(symbolIndexStore.storedPropertySymbols(for: interfaceName, node: contextNode, in: machO))

        if descriptor is ClassDescriptor {
            let entryPoints = SwiftSymbolIndexStore.MemberKind.allCases
                .flatMap { symbolIndexStore.memberSymbols(of: $0, for: interfaceName, node: contextNode, in: machO) }
                .filter { !classMemberFacts.overrideSymbolNames.contains($0.name) }
                .map { AccessLevelRecovery.EntryPoint(symbolName: $0.name, introducesVTableSlot: classMemberFacts.vtableSlotSymbolNames.contains($0.name)) }
            self.exportsEveryMethodBody = recovery.exportsEveryMethodBody(ofClassWithEntryPoints: entryPoints)
        } else {
            self.exportsEveryMethodBody = false
        }
    }

    /// The line above the type's declaration.
    @SemanticStringBuilder
    func typeComment(using configuration: DumperConfiguration) -> SemanticString {
        if let typeAnswer {
            configuration.accessLevelComment(typeAnswer, indentationLevel: 0)
        }
    }

    /// The lines above a stored property, named as the source names it.
    @SemanticStringBuilder
    func fieldComments(forFieldNamed name: String, isVariable: Bool, using configuration: DumperConfiguration) -> SemanticString {
        if !isEnclosedByPrivateOrLocalDeclaration {
            let accessors = accessorsByFieldName[name] ?? []
            if let node = accessors.first?.demangledNode {
                let entryPoints = accessors.map { entryPoint(named: $0.name) }
                if let answer = recovery.accessLevel(ofMember: node, reachedThrough: entryPoints, traits: traits(ofMembersNamed: accessors.map(\.name))) {
                    configuration.accessLevelComment(answer, indentationLevel: configuration.indentation)
                    if answer.level == .public, recovery.hasNarrowerSetter(propertyReachedThrough: entryPoints, isStoredVariable: isVariable) {
                        configuration.setterAccessLevelComment()
                    }
                }
            } else if let answer = recovery.accessLevel(ofStoredPropertyWithoutAccessors: storedPropertySymbolsByFieldName[name]) {
                configuration.accessLevelComment(answer, indentationLevel: configuration.indentation)
            }
        }
    }

    /// The line above a member symbol. `symbolName` is the implementation's,
    /// a method descriptor's symbol without its `Tq`.
    @SemanticStringBuilder
    func memberComment(forSymbolNamed symbolName: String, node: NodeReference, using configuration: DumperConfiguration) -> SemanticString {
        if let answer = recovery.accessLevel(ofMemberSymbol: node, entryPoint: entryPoint(named: symbolName), traits: traits(ofMembersNamed: [symbolName])) {
            configuration.accessLevelComment(answer, indentationLevel: configuration.indentation)
        }
    }

    private func entryPoint(named symbolName: String) -> AccessLevelRecovery.EntryPoint {
        .init(symbolName: symbolName, introducesVTableSlot: classMemberFacts.vtableSlotSymbolNames.contains(symbolName))
    }

    private func traits(ofMembersNamed symbolNames: [String]) -> AccessLevelRecovery.MemberTraits {
        var traits: AccessLevelRecovery.MemberTraits = []
        let isOverride = symbolNames.contains(where: classMemberFacts.overrideSymbolNames.contains)
        if isOverride || symbolNames.contains(where: classMemberFacts.isObjC) {
            traits.insert(.isReachedThroughAnotherDeclaration)
        }
        if isOverride, exportsEveryMethodBody {
            traits.insert(.bodyIsExportedRegardless)
        }
        return traits
    }
}
