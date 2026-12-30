import Demangling
import SwiftInspection

/// Which containers the versions of a comparison cannot show, whatever axis
/// they are on (evolution proposals `evolution-unobservable-presence` and
/// `legacy-swift-metadata`). The evolution builder and the two-sided differ
/// both ask here.
///
/// A container is matched by its key alone. Metadata from before Swift 5.0
/// can lack what the key is made of, so that one declaration has different
/// keys in two versions and neither is to be taken for missing:
///
/// - A private type it does not say the surroundings of goes by the address
///   of its record, `Tea.(CodingKeys in $1a2b3c)`, another one in every
///   version. It can be any type of the same module, name and kind.
/// - A constraint of a `where` clause that is not recorded is not part of the
///   key either. ``ContainerKeyAlignment`` matches what it can; among several
///   containers that may be one another, nothing tells which is which. One
///   that no container of the other version can be is missing there.
/// - Whether a conformance is retroactive is part of its key, and not every
///   version says so as the later ones do. ``ContainerKeyAlignment`` matches
///   these: a type conforms to a protocol once under one clause, so there are
///   never several.
struct ContainerVisibility {
    let versions: [VersionVisibility]
    private let keyAlignment: ContainerKeyAlignment
    /// `nil` when every version says what its types are declared in.
    private let typePlacement: TypePlacement?
    /// Per version, what it shows of the members of a container the metadata
    /// says everything about.
    private let memberVisibilities: [MemberVisibility]
    private let hasUnrecordedFacts: Bool
    private let hasUnrecordedRequirementNames: Bool

    /// `snapshots` have their keys aligned by `keyAlignment` already.
    init(of snapshots: [ABISnapshot], keyAlignment: ContainerKeyAlignment) {
        let versions = snapshots.map { VersionVisibility($0) }
        self.versions = versions
        self.keyAlignment = keyAlignment
        typePlacement = versions.contains { $0.unrecordedFacts.contains(.enclosingTypes) } ? TypePlacement(typesByVersion: snapshots.map(\.types)) : nil
        memberVisibilities = versions.map { $0.ofMembers(in: nil) }
        hasUnrecordedFacts = versions.contains { !$0.unrecordedFacts.isEmpty }
        hasUnrecordedRequirementNames = versions.contains { $0.unrecordedFacts.contains(.requirementNames) }
    }

    /// Whether a container may be missing from the version and still exist.
    func hidesContainers(inVersionAt versionIndex: Int) -> Bool {
        versions[versionIndex].hidesNonExportedMembers || typePlacement != nil || keyAlignment.isNeeded
    }

    /// Why the version at `versionIndex` could have `container`, which the one
    /// at `neighbourIndex` has, and not show it; `nil` when its absence is an
    /// observation.
    func concealment(of container: ContainerSnapshot, inVersionAt neighbourIndex: Int, fromVersionAt versionIndex: Int) -> ConcealmentReason? {
        if versions[versionIndex].hidesNonExportedMembers, container.needsLocalSymbolsToBeSeen {
            return .noLocalSwiftSymbols
        }
        let unrecordedFacts = versions[versionIndex].unrecordedFacts.union(versions[neighbourIndex].unrecordedFacts)
        if unrecordedFacts.contains(.enclosingTypes), let typePlacement {
            let isConcealed = { (typeSortKey: String) in
                typePlacement.isConcealed(typeWithSortKey: typeSortKey, inVersionAt: versionIndex, recordsPlacement: !versions[versionIndex].unrecordedFacts.contains(.enclosingTypes))
            }
            switch container.kind {
            case .type:
                if isConcealed(container.key.sortKey) { return .unrecorded(.enclosingTypes) }
            case .typeExtension, .conformanceExtension:
                if let components = ExtensionContainerKeyComponents(container.key), isConcealed(components.targetSortKey) { return .extendsConcealedType }
            case .protocol, .protocolExtension, .typeAliasExtension:
                break
            }
        }
        if unrecordedFacts.contains(.genericRequirements), keyAlignment.hasContainer(thatMayBe: container.key, ofVersionAt: neighbourIndex, inVersionAt: versionIndex) {
            return .unrecorded(.genericRequirements)
        }
        return nil
    }

    /// What each version shows of the members of one container, its own in
    /// `perVersion`; of the globals without one.
    func ofMembers(in perVersion: [ContainerSnapshot?]? = nil) -> [MemberVisibility] {
        guard hasUnrecordedFacts, let perVersion else { return memberVisibilities }
        return zip(versions, perVersion).map { version, container in
            var visibility = version.ofMembers(in: container)
            if hasUnrecordedRequirementNames, let container, container.kind == .protocol {
                visibility.requirementSlots = RequirementSlots(of: container, recordsNames: !version.unrecordedFacts.contains(.requirementNames))
            }
            return visibility
        }
    }
}

// MARK: - Types without surroundings

/// Which types of a comparison may be one type, told by module, name and kind
/// where a version does not say what a private type is declared in.
private struct TypePlacement {
    private struct Declaration: Hashable {
        let moduleName: String
        let name: String
        let kind: Node.Kind
    }

    private struct PlacedDeclaration {
        let declaration: Declaration
        /// The type goes by the address of its record
        /// (`LocalTypeNaming.positionBased`).
        let isNamedByPosition: Bool
    }

    private let placedDeclarations: [String: PlacedDeclaration]
    /// Per version: the keys of its types, and what they declare.
    private let sortKeysByVersion: [Set<String>]
    private let declarationsByVersion: [Set<Declaration>]
    private let declarationsNamedByPositionByVersion: [Set<Declaration>]

    init(typesByVersion: [[ContainerSnapshot]]) {
        var placedDeclarations: [String: PlacedDeclaration] = [:]
        for type in typesByVersion.joined() where placedDeclarations[type.key.sortKey] == nil {
            placedDeclarations[type.key.sortKey] = Self.placedDeclaration(of: type.key)
        }
        self.placedDeclarations = placedDeclarations
        sortKeysByVersion = typesByVersion.map { types in Set(types.map(\.key.sortKey)) }
        declarationsByVersion = sortKeysByVersion.map { sortKeys in
            Set(sortKeys.compactMap { placedDeclarations[$0]?.declaration })
        }
        declarationsNamedByPositionByVersion = sortKeysByVersion.map { sortKeys in
            Set(sortKeys.compactMap { sortKey in
                placedDeclarations[sortKey].flatMap { $0.isNamedByPosition ? $0.declaration : nil }
            })
        }
    }

    /// Whether the version at `versionIndex` lacks the type and has one it may
    /// be: for a type named by its position any type of its name, for another
    /// type one that is named by position. The latter takes a version that
    /// does not record what its types are declared in, or it would be a local
    /// type.
    func isConcealed(typeWithSortKey sortKey: String, inVersionAt versionIndex: Int, recordsPlacement: Bool) -> Bool {
        guard let placedDeclaration = placedDeclarations[sortKey], !sortKeysByVersion[versionIndex].contains(sortKey) else { return false }
        if placedDeclaration.isNamedByPosition {
            return declarationsByVersion[versionIndex].contains(placedDeclaration.declaration)
        }
        return !recordsPlacement && declarationsNamedByPositionByVersion[versionIndex].contains(placedDeclaration.declaration)
    }

    private static func placedDeclaration(of key: ABIKey) -> PlacedDeclaration? {
        guard let nominal = key.nominalTypeNode, let declaredName = nominal.children.at(1) else { return nil }
        // Without the discriminator or the address that comes with it.
        let name = switch declaredName.kind {
        case .privateDeclName, .localDeclName: declaredName.children.at(1)?.text
        default: declaredName.text
        }
        // The first child of every context is the one around it, and an
        // extension's the module it is written in.
        var outermostContext = nominal
        while let context = outermostContext.children.first {
            outermostContext = context
        }
        guard let name, outermostContext.kind == .module, let moduleName = outermostContext.text else { return nil }
        return PlacedDeclaration(
            declaration: Declaration(moduleName: moduleName, name: name, kind: nominal.kind),
            isNamedByPosition: nominal.isPlacedByPosition
        )
    }
}

extension Node {
    /// Whether this type or one it is nested in goes by a position.
    fileprivate var isPlacedByPosition: Bool {
        var current = self
        while true {
            if current.localTypeNaming == .positionBased { return true }
            guard let context = current.children.first else { return false }
            current = context
        }
    }
}

extension ABIKey {
    /// The nominal type a type container's key is the mangling of; `nil` for a
    /// key that is no mangling.
    var nominalTypeNode: Node? {
        guard case .mangled(let mangledName) = self,
              var node = try? demangleAsNodeTransient(mangledName, isType: !mangledName.hasPrefix("$"))
        else { return nil }
        while node.kind == .global || node.kind == .type, let child = node.children.first {
            node = child
        }
        return node
    }
}
