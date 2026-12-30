import Demangling
import Foundation
import MachOSwiftSection
import OrderedCollections
import SwiftDeclaration
import SwiftInspection
import SwiftSymbols

/// Diffs the Swift ABI of two indexed modules by keying every declaration on
/// its remangled `Node` and computing a recursive three-way set difference.
///
/// Synchronous and Mach-O-free: it operates purely on the (already-indexed)
/// `SwiftDeclaration` model. Build the two `ABIModule` inputs from two prepared
/// indexers, then call ``diff(old:new:)``. It walks every category the indexer
/// classifies — types, protocols, the four extension buckets, and globals —
/// reusing one generic matcher. Output arrays are sorted deterministically.
public struct ABIDiffer: Sendable {
    public init() {}

    // MARK: - Top level

    /// Diff two live modules. Equivalent to freezing both into snapshots and
    /// diffing those — the two entry points share one algorithm, so a live diff
    /// and a baseline diff can never disagree.
    public func diff(old: ABIModule, new: ABIModule) -> ABIDiff {
        diff(old: snapshot(of: old), new: snapshot(of: new))
    }

    /// Diff two persisted baselines, carrying each document's provenance onto
    /// the result so reports can name the binaries they describe.
    public func diff(old: ABISnapshotDocument, new: ABISnapshotDocument) -> ABIDiff {
        diff(
            old: old.snapshot,
            new: new.snapshot,
            oldProvenance: old.provenance,
            newProvenance: new.provenance
        )
    }

    /// Diff two frozen snapshots. Pure value-data computation — no model, no
    /// Mach-O — so it is fully unit-testable and runs against persisted
    /// baselines. The optional provenances are stamped onto the result verbatim
    /// (they never affect the comparison).
    public func diff(
        old: ABISnapshot,
        new: ABISnapshot,
        oldProvenance: ABIProvenance? = nil,
        newProvenance: ABIProvenance? = nil
    ) -> ABIDiff {
        let candidateDiagnostics = ABIDiffDiagnostics(
            oldSideKeyCollisions: old.keyCollisions(),
            newSideKeyCollisions: new.keyCollisions(),
            oldSideRemangleFallbacks: old.remangleFallbacks(),
            newSideRemangleFallbacks: new.remangleFallbacks()
        )
        let diagnostics = candidateDiagnostics.isEmpty ? nil : candidateDiagnostics
        let keyAlignment = ContainerKeyAlignment(of: [[old], [new]])
        let alignedOld = keyAlignment.aligned(old, inVersionAt: DiffSide.old.versionIndex)
        let alignedNew = keyAlignment.aligned(new, inVersionAt: DiffSide.new.versionIndex)
        let visibility = ContainerVisibility(of: [alignedOld, alignedNew], keyAlignment: keyAlignment)
        let globalVisibilities = visibility.ofMembers()
        var unobservableDeclarations: [UnobservableDeclaration] = []
        let types = diffContainerSnapshots(alignedOld.types, alignedNew.types, visibility, &unobservableDeclarations)
        let protocols = diffContainerSnapshots(alignedOld.protocols, alignedNew.protocols, visibility, &unobservableDeclarations)
        let typeExtensions = diffContainerSnapshots(alignedOld.typeExtensions, alignedNew.typeExtensions, visibility, &unobservableDeclarations)
        let protocolExtensions = diffContainerSnapshots(alignedOld.protocolExtensions, alignedNew.protocolExtensions, visibility, &unobservableDeclarations)
        let typeAliasExtensions = diffContainerSnapshots(alignedOld.typeAliasExtensions, alignedNew.typeAliasExtensions, visibility, &unobservableDeclarations)
        let conformanceExtensions = diffContainerSnapshots(alignedOld.conformanceExtensions, alignedNew.conformanceExtensions, visibility, &unobservableDeclarations)
        let globalVariables = diffMembers(old: old.globalVariables, new: new.globalVariables, globalVisibilities, container: nil, &unobservableDeclarations)
        let globalFunctions = diffMembers(old: old.globalFunctions, new: new.globalFunctions, globalVisibilities, container: nil, &unobservableDeclarations)
        // Grouped by container, the container itself ahead of its members.
        unobservableDeclarations.sort { left, right in
            (left.containerName ?? "", left.memberKind == nil ? 0 : 1, left.key.sortKey, left.side.rawValue)
                < (right.containerName ?? "", right.memberKind == nil ? 0 : 1, right.key.sortKey, right.side.rawValue)
        }
        return ABIDiff(
            types: types,
            protocols: protocols,
            typeExtensions: typeExtensions,
            protocolExtensions: protocolExtensions,
            typeAliasExtensions: typeAliasExtensions,
            conformanceExtensions: conformanceExtensions,
            globalVariables: globalVariables,
            globalFunctions: globalFunctions,
            oldProvenance: oldProvenance,
            newProvenance: newProvenance,
            diagnostics: diagnostics,
            unobservableDeclarations: unobservableDeclarations.isEmpty ? nil : unobservableDeclarations,
            oldUnrecordedFacts: old.unrecordedFacts.isEmpty ? nil : old.unrecordedFacts,
            newUnrecordedFacts: new.unrecordedFacts.isEmpty ? nil : new.unrecordedFacts
        )
    }

    // MARK: - Freeze (ABIModule -> ABISnapshot)

    /// Freeze a live, Mach-O-coupled module into a persistable snapshot by
    /// projecting every declaration into its diff records. All of the model
    /// knowledge lives here; the diff above is then pure data over the result.
    public func snapshot(of module: ABIModule) -> ABISnapshot {
        let exportVerdicts = MemberExportVerdicts(module.memberExportVerdict, isNamedOnlyByMethodDescriptor: module.isNamedOnlyByMethodDescriptor)
        let unrecordedFacts = module.unrecordedFacts
        return ABISnapshot(
            types: containerSnapshots(
                Array(module.allTypeDefinitions.values),
                containerKind: .type,
                key: { ABIKey.makeUnwrappingType(for: $0.typeName.node) },
                name: { $0.typeName.name(using: .default) },
                members: { self.memberRecords(of: $0, exportVerdicts: exportVerdicts, unrecordedFacts: unrecordedFacts) },
                hasUnrecordedFields: { unrecordedFacts.contains(.fieldTypes) && Self.hasUnrecordedFields($0) }
            ),
            protocols: module.allProtocolDefinitions.values.map { containerSnapshot(of: $0, exportVerdicts: exportVerdicts) },
            typeExtensions: extensionContainerSnapshots(module.typeExtensionDefinitions, .typeExtension, exportVerdicts, unrecordedFacts),
            protocolExtensions: extensionContainerSnapshots(module.protocolExtensionDefinitions, .protocolExtension, exportVerdicts, unrecordedFacts),
            typeAliasExtensions: extensionContainerSnapshots(module.typeAliasExtensionDefinitions, .typeAliasExtension, exportVerdicts, unrecordedFacts),
            conformanceExtensions: extensionContainerSnapshots(module.conformanceExtensionDefinitions, .conformanceExtension, exportVerdicts, unrecordedFacts),
            globalVariables: module.globalVariableDefinitions.map { MemberRecord.make($0).withIsExported(exportVerdicts.isExported($0)) },
            globalFunctions: module.globalFunctionDefinitions.map { MemberRecord.make($0).withIsExported(exportVerdicts.isExported($0)) },
            hasLocalSwiftSymbols: module.hasLocalSwiftSymbols,
            unrecordedFacts: unrecordedFacts
        )
    }

    private func containerSnapshot(of definition: ProtocolDefinition, exportVerdicts: MemberExportVerdicts) -> ContainerSnapshot {
        let requirementRecords = namedRequirementRecords(of: definition, exportVerdicts: exportVerdicts)
        return ContainerSnapshot(
            key: ABIKey.makeUnwrappingType(for: definition.protocolName.node),
            name: definition.protocolName.name(using: .default),
            kind: .protocol,
            members: memberRecords(of: definition, requirementRecords: requirementRecords),
            namedRequirements: Self.namedRequirements(of: definition, requirementRecords: requirementRecords)
        )
    }

    private func containerSnapshots<Container>(
        _ containers: [Container],
        containerKind: ContainerKind,
        key: (Container) -> ABIKey,
        name: (Container) -> String,
        members: (Container) -> [MemberRecord],
        hasUnrecordedFields: (Container) -> Bool = { _ in false }
    ) -> [ContainerSnapshot] {
        containers.map { container in
            ContainerSnapshot(
                key: key(container),
                name: name(container),
                kind: containerKind,
                members: members(container),
                hasUnrecordedFields: hasUnrecordedFields(container) ? true : nil
            )
        }
    }

    /// One indexer extension bucket maps an `ExtensionName` (target + kind) to
    /// *many* `ExtensionDefinition`s — the indexer splits a type's
    /// conformances, conditional blocks, and synthetic nested-type blocks into
    /// separate definitions filed under one name. We freeze one
    /// `ContainerSnapshot` per **(target, protocol, where clause,
    /// retroactive)** sub-group, merging member records only within a
    /// sub-group. A conformance appearing or disappearing is therefore a
    /// clean container-level change, a `where`-clause change flips the
    /// container's identity (removed+added, per `ContainerChange`'s
    /// identity doctrine), and two conditional blocks never share a member
    /// keying scope — the one realistic key-collision source is gone
    /// structurally (the diagnostics channel stays as a backstop).
    private func extensionContainerSnapshots(
        _ buckets: OrderedDictionary<ExtensionName, [ExtensionDefinition]>,
        _ containerKind: ContainerKind,
        _ exportVerdicts: MemberExportVerdicts,
        _ unrecordedFacts: ABIUnrecordedFacts
    ) -> [ContainerSnapshot] {
        buckets.flatMap { name, definitions -> [ContainerSnapshot] in
            var groupedDefinitions: OrderedDictionary<ABIKey, [ExtensionDefinition]> = [:]
            for definition in definitions {
                groupedDefinitions[Self.extensionContainerKey(for: name, of: definition), default: []].append(definition)
            }
            return groupedDefinitions.map { containerKey, groupDefinitions in
                // Same key ⇒ same (protocol, where, retroactive) components by
                // construction, so any group member can describe the group.
                let representative = groupDefinitions[0]
                let protocolText = representative.conformingProtocolName?.name(using: .default)
                let whereText = representative.genericSignature?.print(using: .default)
                var displayName = name.name(using: .default)
                if let protocolText { displayName += ": " + protocolText }
                if let whereText { displayName += " " + whereText }
                if representative.isRetroactive { displayName += " (retroactive)" }
                return ContainerSnapshot(
                    key: containerKey,
                    name: displayName,
                    kind: containerKind,
                    conformedProtocolName: protocolText,
                    whereClauseText: whereText,
                    members: groupDefinitions.flatMap { self.memberRecords(of: $0, exportVerdicts: exportVerdicts, unrecordedFacts: unrecordedFacts) }
                )
            }
        }
    }

    // MARK: - Snapshot diff (ABISnapshot -> ABIDiff)

    /// Match container snapshots by key, then diff each matched pair's members.
    /// One helper serves every axis — types, protocols, and all four extension
    /// buckets — since they are all `[ContainerSnapshot]` once frozen.
    ///
    /// A container one side has and the other side could not show
    /// (`ContainerVisibility`) is neither removed nor added: it goes to
    /// `unobservableDeclarations`, its members unlisted like an added or
    /// removed container's — exactly the lineages a two-version evolution
    /// leaves unobservable. An extension of a type that is there already is
    /// not listed again.
    private func diffContainerSnapshots(
        _ old: [ContainerSnapshot],
        _ new: [ContainerSnapshot],
        _ visibility: ContainerVisibility,
        _ unobservableDeclarations: inout [UnobservableDeclaration]
    ) -> [ContainerChange] {
        let matched = threeWayMatch(old: old, new: new) { container, _ in container.key }

        var changes: [ContainerChange] = []
        for container in matched.removed {
            if let reason = visibility.concealment(of: container, inVersionAt: DiffSide.old.versionIndex, fromVersionAt: DiffSide.new.versionIndex) {
                unobservableDeclarations.append(contentsOf: Self.unobservableDeclarations(of: container, side: .new, reason: reason))
            } else {
                changes.append(ContainerChange(key: container.key, name: container.name, containerKind: container.kind, status: .removed, memberChanges: []))
            }
        }
        for container in matched.added {
            if let reason = visibility.concealment(of: container, inVersionAt: DiffSide.new.versionIndex, fromVersionAt: DiffSide.old.versionIndex) {
                unobservableDeclarations.append(contentsOf: Self.unobservableDeclarations(of: container, side: .old, reason: reason))
            } else {
                changes.append(ContainerChange(key: container.key, name: container.name, containerKind: container.kind, status: .added, memberChanges: []))
            }
        }
        for (_, oldContainer, newContainer) in matched.common {
            let memberVisibilities = visibility.ofMembers(in: [oldContainer, newContainer])
            let memberChanges = diffMembers(old: oldContainer.members, new: newContainer.members, memberVisibilities, container: newContainer, &unobservableDeclarations)
            if !memberChanges.isEmpty {
                changes.append(ContainerChange(
                    key: newContainer.key,
                    name: newContainer.name,
                    containerKind: newContainer.kind,
                    status: .modified,
                    memberChanges: memberChanges
                ))
            }
        }
        return sorted(changes, key: \.key, status: \.status)
    }

    /// Identity for one extension container: target + kind token + the
    /// conformed protocol + the `where`-clause fingerprint + the retroactive
    /// flag. Exposed so the diffable-interface renderer can match extension
    /// containers across the two binaries with the exact key the differ uses
    /// (one source of truth — no drift between the verdict and the annotated
    /// interface).
    ///
    /// The protocol and `where` fingerprints ride the remangle-preferred
    /// `ABIKey` path, so they inherit the same cross-toolchain caveat as every
    /// other key (limitation 2 in the design doc).
    public static func extensionContainerKey(for name: ExtensionName, of definition: ExtensionDefinition) -> ABIKey {
        extensionContainerKey(
            kindToken: extensionKindToken(name.kind),
            targetSortKey: ABIKey.makeUnwrappingType(for: name.node).sortKey,
            protocolSortKey: definition.conformingProtocolName.map { ABIKey.makeUnwrappingType(for: $0.node).sortKey },
            whereSortKey: definition.genericSignature.map { ABIKey.make(for: $0).sortKey },
            isRetroactive: definition.isRetroactive
        )
    }

    /// The pure composition seam behind ``extensionContainerKey(for:of:)`` —
    /// unit-testable without a Mach-O-built definition.
    static func extensionContainerKey(
        kindToken: String,
        targetSortKey: String,
        protocolSortKey: String?,
        whereSortKey: String?,
        isRetroactive: Bool
    ) -> ABIKey {
        .printed("extbucket:\(kindToken)|\(targetSortKey)|proto:\(protocolSortKey ?? "-")|where:\(whereSortKey ?? "-")|retro:\(isRetroactive ? "1" : "0")")
    }

    /// Stable token per extension kind — an explicit switch rather than
    /// `String(describing:)` reflection, so identity is injective by code.
    static func extensionKindToken(_ kind: ExtensionKind) -> String {
        switch kind {
        case .type(.struct): return "struct"
        case .type(.class): return "class"
        case .type(.enum): return "enum"
        case .protocol: return "protocol"
        case .typeAlias: return "typeAlias"
        }
    }

    // MARK: - Member projection

    /// Projects the eight member collections every `Definition` shares (types,
    /// protocols, and extensions all expose them). The kind-specific extras —
    /// stored fields / enum cases / `deinit` for types, associated types for
    /// protocols — are layered on by the concrete overloads below.
    func sharedMemberRecords(of definition: some Definition, exportVerdicts: MemberExportVerdicts = MemberExportVerdicts(nil)) -> [MemberRecord] {
        func record(ofVariable variable: VariableDefinition) -> MemberRecord {
            MemberRecord.make(variable)
                .withIsExported(exportVerdicts.isExported(variable))
                .withIsNamedOnlyByMethodDescriptor(exportVerdicts.isNamedOnlyByMethodDescriptor(variable))
        }
        func record(ofFunction function: FunctionDefinition) -> MemberRecord {
            MemberRecord.make(function)
                .withIsExported(exportVerdicts.isExported(function))
                .withIsNamedOnlyByMethodDescriptor(exportVerdicts.isNamedOnlyByMethodDescriptor(function))
        }
        func record(ofSubscript subscriptDefinition: SubscriptDefinition) -> MemberRecord {
            MemberRecord.make(subscriptDefinition)
                .withIsExported(exportVerdicts.isExported(subscriptDefinition))
                .withIsNamedOnlyByMethodDescriptor(exportVerdicts.isNamedOnlyByMethodDescriptor(subscriptDefinition))
        }
        var records: [MemberRecord] = []
        records.append(contentsOf: definition.variables.map(record(ofVariable:)))
        records.append(contentsOf: definition.staticVariables.map(record(ofVariable:)))
        records.append(contentsOf: definition.functions.map(record(ofFunction:)))
        records.append(contentsOf: definition.staticFunctions.map(record(ofFunction:)))
        records.append(contentsOf: definition.subscripts.map(record(ofSubscript:)))
        records.append(contentsOf: definition.staticSubscripts.map(record(ofSubscript:)))
        records.append(contentsOf: definition.allocators.map(record(ofFunction:)))
        records.append(contentsOf: definition.constructors.map(record(ofFunction:)))
        return records
    }

    /// A type adds stored fields (or order-sensitive enum cases) and `deinit`
    /// on top of the shared members.
    ///
    /// `unrecordedFacts` are what the image does not record: a field whose
    /// type is among them is marked, so that no comparison takes the gap for
    /// its type.
    func memberRecords(
        of definition: TypeDefinition,
        exportVerdicts: MemberExportVerdicts = MemberExportVerdicts(nil),
        unrecordedFacts: ABIUnrecordedFacts = []
    ) -> [MemberRecord] {
        var records = sharedMemberRecords(of: definition, exportVerdicts: exportVerdicts)
        // A `@_rawLayout(like:)` struct's artificial `_rawLayout` record
        // (Swift 6.4) describes storage for offline layout tools; it is not a
        // stored property, and a binary built by an older compiler has no such
        // record, so keying on it would report a toolchain difference as an
        // ABI change.
        let isEnum = if case .enum = definition.typeContextDescriptorWrapper { true } else { false }
        for (fieldIndex, field) in definition.fields.enumerated() where isEnum || !field.isRawLayoutStorage {
            records.append(Self.fieldRecord(of: field, at: fieldIndex, in: definition, unrecordedFacts: unrecordedFacts))
        }
        if definition.hasDeallocator {
            records.append(MemberRecord.makeDeinit().withIsExported(exportVerdicts.isExported(deallocatorOf: definition)))
        }
        return records
    }

    /// The record of a stored property, or of an enum's case, which is told by
    /// its place among the fields as well. `unrecordedFacts` as for the records
    /// of the whole type.
    package static func fieldRecord(
        of field: FieldDefinition,
        at fieldIndex: Int,
        in definition: TypeDefinition,
        unrecordedFacts: ABIUnrecordedFacts
    ) -> MemberRecord {
        guard case .enum(let enumDescriptor) = definition.typeContextDescriptorWrapper else {
            return MemberRecord.make(field).withHasUnrecordedType(hasUnrecordedType(field, isTyped: true, unrecordedFacts))
        }
        // The cases with a payload come first.
        let isTyped = !unrecordedFacts.isEmpty && fieldIndex < enumDescriptor.numberOfPayloadCases
        return MemberRecord.makeCase(field, tag: fieldIndex).withHasUnrecordedType(hasUnrecordedType(field, isTyped: isTyped, unrecordedFacts))
    }

    /// Whether the image says less of the type of `field` than the source has:
    /// nothing, for a field that must have one (`isTyped`), or the name of a
    /// private type by its position alone, for want of its surroundings.
    private static func hasUnrecordedType(_ field: FieldDefinition, isTyped: Bool, _ unrecordedFacts: ABIUnrecordedFacts) -> Bool {
        if unrecordedFacts.contains(.fieldTypes), isTyped, !field.flags.contains(.hasMangledTypeName) {
            return true
        }
        return unrecordedFacts.contains(.enclosingTypes) && field.typeNode.contains(where: { $0.isPositionBasedPrivateName })
    }

    /// Whether the image says of the stored properties or cases of a type how
    /// many there are and nothing else.
    private static func hasUnrecordedFields(_ definition: TypeDefinition) -> Bool {
        guard definition.fields.isEmpty else { return false }
        return switch definition.typeContextDescriptorWrapper {
        case .enum(let enumDescriptor): enumDescriptor.numberOfCases > 0
        case .struct(let structDescriptor): structDescriptor.layout.numFields > 0
        case .class(let classDescriptor): classDescriptor.layout.numFields > 0
        }
    }

    /// A protocol adds its associated-type requirements and its
    /// symbol-stripped witness-table slots on top of the shared members, so a
    /// PWT-shape change is visible even when every requirement symbol is
    /// stripped (the OS-framework norm). The stripped facts are Mach-O-free
    /// accessors on `StrippedSymbolicRequirement` — populated by
    /// `ProtocolDefinition.index(in:)`, which every snapshot producer runs
    /// before freezing.
    ///
    /// Every resolved member here is a requirement, so it also carries the
    /// default-implementation fact for the verdict: its PWT slot offsets
    /// (one per accessor for variables/subscripts) are correlated against the
    /// descriptor-exact `defaultedRequirementPWTOffsets` — all slots defaulted
    /// ⇒ `true`, any slot not ⇒ `false`, any offset missing ⇒ `nil` (verdict
    /// degrades to the status rule). Deliberately built per-collection rather
    /// than via `sharedMemberRecords`, which serves types/extensions where the
    /// fact does not apply.
    func memberRecords(of definition: ProtocolDefinition, exportVerdicts: MemberExportVerdicts = MemberExportVerdicts(nil)) -> [MemberRecord] {
        memberRecords(of: definition, requirementRecords: namedRequirementRecords(of: definition, exportVerdicts: exportVerdicts))
    }

    /// The members of a protocol that are requirements with a name, each with
    /// its places in the witness table: one per accessor for variables and
    /// subscripts.
    private func namedRequirementRecords(of definition: ProtocolDefinition, exportVerdicts: MemberExportVerdicts) -> [(record: MemberRecord, slotOffsets: [Int?])] {
        let defaultedOffsets = definition.defaultedRequirementPWTOffsets
        func requirement(_ record: MemberRecord, isExported: Bool?, slotOffsets: [Int?]) -> (record: MemberRecord, slotOffsets: [Int?]) {
            let hasDefaultImplementation = Self.requirementDefaultImplementationFlag(slotOffsets: slotOffsets, defaultedOffsets: defaultedOffsets)
            return (record.withHasDefaultImplementation(hasDefaultImplementation).withIsExported(isExported), slotOffsets)
        }
        func requirement(ofVariable variable: VariableDefinition) -> (record: MemberRecord, slotOffsets: [Int?]) {
            requirement(.make(variable), isExported: exportVerdicts.isExported(variable), slotOffsets: variable.accessors.map(\.offset))
        }
        func requirement(ofFunction function: FunctionDefinition) -> (record: MemberRecord, slotOffsets: [Int?]) {
            requirement(.make(function), isExported: exportVerdicts.isExported(function), slotOffsets: [function.offset])
        }
        func requirement(ofSubscript subscriptDefinition: SubscriptDefinition) -> (record: MemberRecord, slotOffsets: [Int?]) {
            requirement(.make(subscriptDefinition), isExported: exportVerdicts.isExported(subscriptDefinition), slotOffsets: subscriptDefinition.accessors.map(\.offset))
        }
        var requirements: [(record: MemberRecord, slotOffsets: [Int?])] = []
        requirements.append(contentsOf: definition.variables.map(requirement(ofVariable:)))
        requirements.append(contentsOf: definition.staticVariables.map(requirement(ofVariable:)))
        requirements.append(contentsOf: definition.functions.map(requirement(ofFunction:)))
        requirements.append(contentsOf: definition.staticFunctions.map(requirement(ofFunction:)))
        requirements.append(contentsOf: definition.subscripts.map(requirement(ofSubscript:)))
        requirements.append(contentsOf: definition.staticSubscripts.map(requirement(ofSubscript:)))
        requirements.append(contentsOf: definition.allocators.map(requirement(ofFunction:)))
        requirements.append(contentsOf: definition.constructors.map(requirement(ofFunction:)))
        return requirements
    }

    /// The requirements of a protocol that have a name, those among them that
    /// are no member included: every place in the witness table that no
    /// stripped requirement takes. `nil` when there are none, and when the
    /// requirements were not read.
    private static func namedRequirements(of definition: ProtocolDefinition, requirementRecords: [(record: MemberRecord, slotOffsets: [Int?])]) -> [NamedRequirement]? {
        guard definition.isIndexed else { return nil }
        var memberKeysByOffset: [Int: ABIKey] = [:]
        for (record, slotOffsets) in requirementRecords {
            for case let slotOffset? in slotOffsets {
                memberKeysByOffset[slotOffset] = record.identityKey
            }
        }
        let strippedOffsets = Set(definition.strippedSymbolicRequirements.map(\.pwtOffset))
        // As the index counts them: the conformance comes first in the table,
        // then one pointer for each requirement of the descriptor.
        let namedRequirements = (0 ..< Int(definition.protocolDescriptor.layout.numRequirements)).compactMap { requirementIndex -> NamedRequirement? in
            let pwtOffset = (requirementIndex + 1) * MemoryLayout<StoredPointer>.size
            guard !strippedOffsets.contains(pwtOffset) else { return nil }
            return NamedRequirement(pwtOffset: pwtOffset, memberKey: memberKeysByOffset[pwtOffset])
        }
        return namedRequirements.isEmpty ? nil : namedRequirements
    }

    private func memberRecords(of definition: ProtocolDefinition, requirementRecords: [(record: MemberRecord, slotOffsets: [Int?])]) -> [MemberRecord] {
        var records = requirementRecords.map { $0.record }
        records.append(contentsOf: definition.associatedTypes.map(MemberRecord.makeAssociatedType))
        records.append(contentsOf: definition.strippedSymbolicRequirements.map {
            MemberRecord.makeProtocolRequirement(
                pwtOffset: $0.pwtOffset,
                kindToken: $0.kindToken,
                isInstance: $0.isInstance,
                isAsync: $0.isAsync,
                hasDefaultImplementation: $0.hasDefaultImplementation
            )
        })
        return records
    }

    /// Whether a resolved requirement (all of whose witness-table slots are
    /// `slotOffsets` — one per accessor for variables/subscripts) carries a
    /// default implementation: all slots defaulted ⇒ `true`, any slot not ⇒
    /// `false`, any offset unavailable ⇒ `nil` (fact unknown).
    static func requirementDefaultImplementationFlag(slotOffsets: [Int?], defaultedOffsets: Set<Int>) -> Bool? {
        let concreteOffsets = slotOffsets.compactMap { $0 }
        guard !concreteOffsets.isEmpty, concreteOffsets.count == slotOffsets.count else { return nil }
        return concreteOffsets.allSatisfy { defaultedOffsets.contains($0) }
    }

    /// An extension contributes its shared members plus its associated-type
    /// **witnesses** — frozen into `ResolvedAssociatedTypeWitness` at index
    /// time precisely because the raw `AssociatedType` records' name accessors
    /// are Mach-O-bound and cannot be resolved here.
    func memberRecords(
        of definition: ExtensionDefinition,
        exportVerdicts: MemberExportVerdicts = MemberExportVerdicts(nil),
        unrecordedFacts: ABIUnrecordedFacts = []
    ) -> [MemberRecord] {
        var records = sharedMemberRecords(of: definition, exportVerdicts: exportVerdicts)
        records.append(contentsOf: definition.resolvedAssociatedTypeWitnesses.map { witness in
            // The printed type is all there is; ` in $` is how it spells the
            // position a private type goes by.
            MemberRecord.makeAssociatedTypeWitness(name: witness.name, substitutedTypeText: witness.substitutedTypeText)
                .withHasUnrecordedType(unrecordedFacts.contains(.enclosingTypes) && witness.substitutedTypeText.contains(" in $"))
        })
        return records
    }

    // MARK: - Member level (test seam)

    /// Three-way set difference over member records, keyed by `identityKey`.
    /// Public so it can be unit-tested without constructing a `Definition`
    /// (whose initializers need a Mach-O). Both sides are taken as able to
    /// show every member.
    public func diffMembers(old: [MemberRecord], new: [MemberRecord]) -> [MemberChange] {
        var unobservableDeclarations: [UnobservableDeclaration] = []
        let showsEveryMember = VersionVisibility.everything.ofMembers(in: nil)
        return diffMembers(old: old, new: new, [showsEveryMember, showsEveryMember], container: nil, &unobservableDeclarations)
    }

    /// ``diffMembers(old:new:)`` with what the old side and the new one can
    /// show, in that order: a member one side has and the other could not show
    /// goes to `unobservableDeclarations` instead of being removed or added.
    func diffMembers(
        old: [MemberRecord],
        new: [MemberRecord],
        _ visibilities: [MemberVisibility],
        container: ContainerSnapshot?,
        _ unobservableDeclarations: inout [UnobservableDeclaration]
    ) -> [MemberChange] {
        let unrecordedFactsInTypes = visibilities.map(\.unrecordedFactsInTypes)
        let keyAlignment = MemberKeyAlignment(of: [old, new], identityKey: { $0.identityKey }, unrecordedFactsByVersion: unrecordedFactsInTypes)
        let matched = threeWayMatch(old: old, new: new) { record, side in keyAlignment.key(for: record.identityKey, inVersionAt: side.versionIndex) }

        let oldVisibility = visibilities[DiffSide.old.versionIndex]
        let newVisibility = visibilities[DiffSide.new.versionIndex]
        var changes: [MemberChange] = []
        for record in matched.removed {
            let concealment = newVisibility.concealment(of: record, shownBy: oldVisibility)
                ?? keyAlignment.concealment(of: record.identityKey, ofVersionAt: DiffSide.old.versionIndex, inVersionAt: DiffSide.new.versionIndex)
            if let reason = concealment {
                unobservableDeclarations.append(Self.unobservableDeclaration(of: record, in: container, side: .new, reason: reason))
            } else {
                changes.append(MemberChange(key: record.identityKey, kind: record.kind, status: .removed, oldSignature: record.signature, newSignature: nil, compatibilityOverride: MemberRecord.compatibilityOverride(old: record, new: nil)))
            }
        }
        for record in matched.added {
            let concealment = oldVisibility.concealment(of: record, shownBy: newVisibility)
                ?? keyAlignment.concealment(of: record.identityKey, ofVersionAt: DiffSide.new.versionIndex, inVersionAt: DiffSide.old.versionIndex)
            if let reason = concealment {
                unobservableDeclarations.append(Self.unobservableDeclaration(of: record, in: container, side: .old, reason: reason))
            } else {
                changes.append(MemberChange(key: record.identityKey, kind: record.kind, status: .added, oldSignature: nil, newSignature: record.signature, compatibilityOverride: MemberRecord.compatibilityOverride(old: nil, new: record)))
            }
        }
        let ignoredFacts = oldVisibility.unrecordedFactsInTypes.union(newVisibility.unrecordedFactsInTypes)
        for (key, oldRecord, newRecord) in matched.common where MemberRecord.isChange(from: oldRecord, to: newRecord, ignoring: ignoredFacts) {
            changes.append(MemberChange(key: key, kind: newRecord.kind, status: .modified, oldSignature: oldRecord.signature, newSignature: newRecord.signature, compatibilityOverride: MemberRecord.compatibilityOverride(old: oldRecord, new: newRecord)))
        }
        return sorted(changes, key: \.key, status: \.status)
    }

    // MARK: - Generic primitives

    /// The single three-way matcher every diff axis specializes: index both
    /// sides by `identity`, then partition into old-only (`removed`), new-only
    /// (`added`), and present-on-both (`common`, as old/new pairs with the key
    /// they have in common). Callers decide how to compare each `common` pair.
    /// An element without an identity takes no part (``keyedFirstWins(_:by:)``).
    private func threeWayMatch<Element>(
        old: [Element],
        new: [Element],
        identity: (Element, UnobservableDeclaration.Side) -> ABIKey?
    ) -> (removed: [Element], added: [Element], common: [(key: ABIKey, old: Element, new: Element)]) {
        let oldByKey = keyedFirstWins(old) { identity($0, .old) }
        let newByKey = keyedFirstWins(new) { identity($0, .new) }

        var removed: [Element] = []
        var added: [Element] = []
        var common: [(key: ABIKey, old: Element, new: Element)] = []

        for (elementKey, element) in oldByKey {
            if let match = newByKey[elementKey] {
                common.append((key: elementKey, old: element, new: match))
            } else {
                removed.append(element)
            }
        }
        for (elementKey, element) in newByKey where oldByKey[elementKey] == nil {
            added.append(element)
        }

        return (removed, added, common)
    }

    /// Deterministic ordering by key string then status, so repeated runs over
    /// the same inputs produce identical output.
    private func sorted<Change>(_ changes: [Change], key: (Change) -> ABIKey, status: (Change) -> ChangeStatus) -> [Change] {
        changes.sorted { left, right in
            (key(left).sortKey, status(left).sortRank) < (key(right).sortKey, status(right).sortRank)
        }
    }
}

/// The sides of a two-sided diff as the versions of an axis, which is what
/// the rules the evolution builder shares go by.
private typealias DiffSide = UnobservableDeclaration.Side

extension DiffSide {
    fileprivate var versionIndex: Int {
        switch self {
        case .old: 0
        case .new: 1
        }
    }
}

extension ABIDiffer {
    /// A container `side` cannot show. Its members are not listed, as an
    /// added or removed container's are not: the container is the entry. Nor
    /// is an extension `side` cannot show for its type's sake: the type is.
    static func unobservableDeclarations(of container: ContainerSnapshot, side: UnobservableDeclaration.Side, reason: ConcealmentReason) -> [UnobservableDeclaration] {
        guard reason != .extendsConcealedType else { return [] }
        return [UnobservableDeclaration(
            side: side,
            key: container.key,
            containerName: container.name,
            containerKind: container.kind,
            memberKind: nil,
            signature: container.name,
            unrecordedFacts: reason.unrecordedFacts
        )]
    }

    /// A member `side` cannot show, filed under its container (`nil` for a
    /// global).
    static func unobservableDeclaration(of record: MemberRecord, in container: ContainerSnapshot?, side: UnobservableDeclaration.Side, reason: ConcealmentReason) -> UnobservableDeclaration {
        UnobservableDeclaration(
            side: side,
            key: record.identityKey,
            containerName: container?.name,
            containerKind: container?.kind,
            memberKind: record.kind,
            signature: record.signature,
            unrecordedFacts: reason.unrecordedFacts
        )
    }
}

extension ConcealmentReason {
    /// What is not recorded, when that is the reason.
    fileprivate var unrecordedFacts: ABIUnrecordedFacts? {
        switch self {
        case .unrecorded(let unrecordedFacts): unrecordedFacts
        case .noLocalSwiftSymbols, .extendsConcealedType: nil
        }
    }
}

/// What only the module's symbols tell of a member, as the freeze asks it:
/// once per symbol-backed record, with the symbol names its definition carries
/// (see ``ABIModule/memberExportVerdict`` and
/// ``ABIModule/isNamedOnlyByMethodDescriptor``). Without a verdict every
/// answer is `nil`.
struct MemberExportVerdicts {
    private let verdict: ((_ symbolNames: [String]) -> Bool?)?
    private let methodDescriptorVerdict: ((_ symbolNames: [String]) -> Bool)?

    init(_ verdict: ((_ symbolNames: [String]) -> Bool?)?, isNamedOnlyByMethodDescriptor: ((_ symbolNames: [String]) -> Bool)? = nil) {
        self.verdict = verdict
        methodDescriptorVerdict = isNamedOnlyByMethodDescriptor
    }

    func isNamedOnlyByMethodDescriptor(_ function: FunctionDefinition) -> Bool {
        guard function.methodDescriptor != nil, let methodDescriptorVerdict else { return false }
        return methodDescriptorVerdict([function.symbol.name])
    }

    /// Of a property or a subscript.
    func isNamedOnlyByMethodDescriptor(_ member: some AccessorRepresentable) -> Bool {
        guard member.hasVTableAccessor, let methodDescriptorVerdict else { return false }
        return methodDescriptorVerdict(member.accessors.map(\.symbol.name))
    }

    func isExported(_ function: FunctionDefinition) -> Bool? {
        answer([function.symbol.name])
    }

    func isExported(_ variable: VariableDefinition) -> Bool? {
        answer(variable.accessors.map(\.symbol.name))
    }

    func isExported(_ subscriptDefinition: SubscriptDefinition) -> Bool? {
        answer(subscriptDefinition.accessors.map(\.symbol.name))
    }

    func isExported(deallocatorOf typeDefinition: TypeDefinition) -> Bool? {
        guard let deallocatorSymbol = typeDefinition.deallocatorSymbol else { return nil }
        return answer([deallocatorSymbol.name])
    }

    private func answer(_ symbolNames: [String]) -> Bool? {
        guard let verdict else { return nil }
        return verdict(symbolNames)
    }
}
