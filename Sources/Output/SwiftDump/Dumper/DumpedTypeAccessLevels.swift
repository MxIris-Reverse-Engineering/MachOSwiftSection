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
        /// The member symbols that are an `override`.
        var overrideSymbolNames: Set<String> = []

        /// Whether the member is an entry of the class's ObjC method table.
        var isObjC: (_ symbolName: String) -> Bool = { _ in false }

        /// The class's own.
        var methodDescriptors: [MethodDescriptor] = []

        /// Every member symbol of the class.
        var memberSymbols: [DemangledSymbol] = []
    }

    private let recovery: AccessLevelRecovery
    private let typeAnswer: AccessLevelRecovery.Answer?
    private let storedPropertyScope: AccessLevelRecovery.StoredPropertyScope
    /// `nil` where the stored properties do not go by symbols of their own.
    private let storedPropertySymbols: StoredPropertySymbols?
    private let classMemberFacts: ClassMemberFacts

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
        guard configuration.printAccessLevel, let contextNode, var recovery = AccessLevelRecovery(in: machO) else { return nil }
        let nameNode = InternedNodeReferenceCache.shared.reference(interning: contextNode, in: machO)
        if descriptor is ClassDescriptor {
            recovery = recovery.forMembers(
                ofClassNamed: nameNode,
                methodDescriptors: classMemberFacts.methodDescriptors,
                memberSymbolNames: { classMemberFacts.memberSymbols.map(\.name) },
                in: machO
            )
        }
        self.recovery = recovery
        self.classMemberFacts = classMemberFacts

        let verdict = DescriptorExportVerdict.resolve(descriptor: descriptor, nameNode: nameNode, descriptorKind: .nominalTypeDescriptor, in: machO)
        self.typeAnswer = recovery.accessLevel(of: descriptor, named: nameNode, verdict: verdict, in: machO)
        let storedPropertyScope = AccessLevelRecovery.storedPropertyScope(of: descriptor, named: nameNode, in: machO)
        self.storedPropertyScope = storedPropertyScope
        self.storedPropertySymbols = storedPropertyScope != .ownSymbols
            ? nil
            : StoredPropertySymbols(
                ofTypeNamed: interfaceName,
                node: nameNode,
                vtableSlotMembers: classMemberFacts.methodDescriptors.compactMap { $0.attributedMember(in: machO) },
                in: machO
            )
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
        if storedPropertyScope == .enclosingDeclaration {
            configuration.accessLevelComment(.limitedByEnclosingDeclaration, indentationLevel: configuration.indentation)
        } else if let storedPropertySymbols {
            let (answer, hasNarrowerSetter) = recovery.accessLevel(ofStoredPropertyNamed: name, isVariable: isVariable, in: storedPropertySymbols, isReachedThroughAnotherDeclaration: isReachedThroughAnotherDeclaration)
            if let answer {
                configuration.accessLevelComment(answer, indentationLevel: configuration.indentation)
            }
            if hasNarrowerSetter {
                configuration.setterAccessLevelComment()
            }
        }
    }

    /// The line above a member symbol. `symbolName` is the implementation's,
    /// a method descriptor's symbol without its `Tq`.
    @SemanticStringBuilder
    func memberComment(forSymbolNamed symbolName: String, node: NodeReference, using configuration: DumperConfiguration) -> SemanticString {
        if let answer = recovery.accessLevel(ofMemberSymbol: node, named: symbolName, isReachedThroughAnotherDeclaration: isReachedThroughAnotherDeclaration([symbolName])) {
            configuration.accessLevelComment(answer, indentationLevel: configuration.indentation)
        }
    }

    private func isReachedThroughAnotherDeclaration(_ symbolNames: [String]) -> Bool {
        symbolNames.contains { classMemberFacts.overrideSymbolNames.contains($0) && !recovery.hasVTableEntryOfItsOwn(reachedThrough: [$0]) || classMemberFacts.isObjC($0) }
    }
}
