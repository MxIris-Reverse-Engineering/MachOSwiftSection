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

        /// The class's own, whose symbols name the accessors a stripped image
        /// has no implementation symbols for.
        var methodDescriptors: [MethodDescriptor] = []

        /// Every member symbol of the class.
        var memberSymbols: [DemangledSymbol] = []
    }

    private let recovery: AccessLevelRecovery
    private let typeAnswer: AccessLevelRecovery.Answer?
    /// `nil` for a type whose members have no level of their own.
    private let storedPropertySymbols: StoredPropertySymbols?
    private let classMemberFacts: ClassMemberFacts
    private let mayExportEveryMethodBody: Bool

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
        self.storedPropertySymbols = AccessLevelRecovery.leavesMembersUnjudged(in: descriptor, named: nameNode, in: machO)
            ? nil
            : StoredPropertySymbols(
                ofTypeNamed: interfaceName,
                node: nameNode,
                methodDescriptors: classMemberFacts.methodDescriptors,
                introducesVTableSlot: { classMemberFacts.vtableSlotSymbolNames.contains($0.name) },
                in: machO
            )
        self.mayExportEveryMethodBody = descriptor is ClassDescriptor && recovery.mayExportEveryMethodBody(
            ofClassWithEntryPoints: classMemberFacts.memberSymbols
                .filter { !classMemberFacts.overrideSymbolNames.contains($0.name) }
                .map { .init(symbolName: $0.name, introducesVTableSlot: classMemberFacts.vtableSlotSymbolNames.contains($0.name)) }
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
        if let storedPropertySymbols {
            let (answer, hasNarrowerSetter) = recovery.accessLevel(ofStoredPropertyNamed: name, isVariable: isVariable, in: storedPropertySymbols) { entryPoints in
                traits(ofMembersNamed: entryPoints.map(\.symbolName))
            }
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
        if let answer = recovery.accessLevel(ofMemberSymbol: node, entryPoint: entryPoint(named: symbolName), traits: traits(ofMembersNamed: [symbolName])) {
            configuration.accessLevelComment(answer, indentationLevel: configuration.indentation)
        }
    }

    private func entryPoint(named symbolName: String) -> AccessLevelRecovery.EntryPoint {
        .init(symbolName: symbolName, introducesVTableSlot: classMemberFacts.vtableSlotSymbolNames.contains(symbolName))
    }

    private func traits(ofMembersNamed symbolNames: [String]) -> AccessLevelRecovery.MemberTraits {
        var traits: AccessLevelRecovery.MemberTraits = []
        guard symbolNames.contains(where: { classMemberFacts.overrideSymbolNames.contains($0) || classMemberFacts.isObjC($0) }) else { return traits }
        traits.insert(.isReachedThroughAnotherDeclaration)
        if mayExportEveryMethodBody {
            traits.insert(.bodyIsExportedRegardless)
        }
        return traits
    }
}
