import Foundation
import MachOKit
import MachOFoundation
import MachOSwiftSection
@_spi(Internals) import MachOCaches

/// Which of an image's protocol requirement descriptors lies at an offset:
/// a protocol's requirements base, or one of its associated type
/// requirements, with the member's name.
///
/// `swift_getAssociatedTypeWitness` takes two such descriptors, and a thunk
/// hands over its own image's with `adrp` / `add`. A library linked into an
/// app statically and stripped with it (swift-sharing in Ducky and Context)
/// leaves no symbol at either address, but the descriptors are still where
/// the runtime looks for them: the associated type descriptor is the
/// protocol descriptor's requirement of kind
/// `associatedTypeAccessFunction`, and the requirements base the slot one
/// requirement before the table (`TargetProtocolDescriptor::
/// getRequirementBaseDescriptor`). The member's name is the protocol's
/// associated type name list, one name per associated type requirement in
/// table order — what the runtime's `findAssociatedTypeName` reads.
///
/// Built by one sweep over `__swift5_protos` and cached per image; only an
/// address no symbol names makes an environment ask for it.
package struct ProtocolRequirementDescriptorIndex: Sendable {
    /// What one offset is.
    package enum Descriptor: Sendable, Hashable {
        /// The requirements base of the protocol whose descriptor is at
        /// `protocolDescriptorOffset`.
        case requirementsBase(protocolDescriptorOffset: Int)
        /// The associated type requirement `memberName` of the protocol
        /// whose descriptor is at `protocolDescriptorOffset`.
        case associatedType(protocolDescriptorOffset: Int, memberName: String)
    }

    /// One protocol descriptor as the index reads it: where its
    /// requirements base and each requirement are, what kind each
    /// requirement is, and its associated type names.
    package struct ProtocolLayout {
        package var protocolDescriptorOffset: Int
        /// `nil` for a protocol without requirements, which has no base.
        package var requirementsBaseOffset: Int?
        /// In table order; a kind this reader does not know is `nil`.
        package var requirements: [(offset: Int, kind: ProtocolRequirementKind?)]
        /// In the order of the associated type requirements; `nil` when the
        /// list cannot be read.
        package var associatedTypeNames: [String]?

        package init(protocolDescriptorOffset: Int, requirementsBaseOffset: Int?, requirements: [(offset: Int, kind: ProtocolRequirementKind?)], associatedTypeNames: [String]?) {
            self.protocolDescriptorOffset = protocolDescriptorOffset
            self.requirementsBaseOffset = requirementsBaseOffset
            self.requirements = requirements
            self.associatedTypeNames = associatedTypeNames
        }
    }

    private let descriptorsByOffset: [Int: Descriptor]

    /// The index of `protocols`. A protocol whose associated type requirements
    /// and names do not pair up one to one names none of its members — which
    /// name goes with which requirement would be a guess — and a name that
    /// is not a plain identifier (the compiler escapes a raw identifier for
    /// the runtime) names nothing. An offset two descriptors claim is
    /// neither.
    package init(protocols: [ProtocolLayout]) {
        var descriptorsByOffset: [Int: Descriptor] = [:]
        var claimedTwice: Set<Int> = []
        func record(_ descriptor: Descriptor, at offset: Int) {
            if descriptorsByOffset.updateValue(descriptor, forKey: offset) != nil {
                claimedTwice.insert(offset)
            }
        }
        for layout in protocols {
            if let requirementsBaseOffset = layout.requirementsBaseOffset {
                record(.requirementsBase(protocolDescriptorOffset: layout.protocolDescriptorOffset), at: requirementsBaseOffset)
            }
            let associatedTypeRequirementOffsets = layout.requirements.filter { $0.kind == .associatedTypeAccessFunction }.map(\.offset)
            guard !associatedTypeRequirementOffsets.isEmpty,
                  let names = layout.associatedTypeNames,
                  names.count == associatedTypeRequirementOffsets.count
            else { continue }
            for (offset, name) in zip(associatedTypeRequirementOffsets, names) where Self.isPlainIdentifier(name) {
                record(.associatedType(protocolDescriptorOffset: layout.protocolDescriptorOffset, memberName: name), at: offset)
            }
        }
        for offset in claimedTwice {
            descriptorsByOffset[offset] = nil
        }
        self.descriptorsByOffset = descriptorsByOffset
    }

    /// The descriptor at `offset`; `nil` for an offset that is neither a
    /// requirements base nor an associated type requirement — another kind
    /// of requirement, a protocol descriptor itself, any other data.
    package func descriptor(atOffset offset: Int) -> Descriptor? {
        descriptorsByOffset[offset]
    }

    /// The index of `machO`'s own protocols, read once per image.
    package static func index(for machO: MachOFile) -> ProtocolRequirementDescriptorIndex {
        cache.storage(in: machO) { machO in build(for: machO) } ?? ProtocolRequirementDescriptorIndex(protocols: [])
    }

    private static let cache = SharedCache<ProtocolRequirementDescriptorIndex>(evictionGroup: .thunkResolution)

    private static func build(for machO: MachOFile) -> ProtocolRequirementDescriptorIndex {
        guard let protocolDescriptors = try? machO.swift.protocolDescriptors else { return ProtocolRequirementDescriptorIndex(protocols: []) }
        let context = machO.context
        let layouts = protocolDescriptors.compactMap { descriptor -> ProtocolLayout? in
            // A descriptor that cannot be read describes nothing.
            guard let protocolValue = try? MachOSwiftSection.Protocol(descriptor: descriptor, in: context) else { return nil }
            return ProtocolLayout(
                protocolDescriptorOffset: descriptor.offset,
                requirementsBaseOffset: protocolValue.baseRequirement?.offset,
                requirements: protocolValue.requirements.map { ($0.offset, $0.layout.flags.kind) },
                associatedTypeNames: try? descriptor.associatedTypes(in: context)
            )
        }
        return ProtocolRequirementDescriptorIndex(protocols: layouts)
    }

    /// Whether `name` is a member name as the source spells it: not empty,
    /// and no ASCII character but letters, digits and the underscore.
    private static func isPlainIdentifier(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, !(first.isASCII && ("0" ... "9").contains(first)) else { return false }
        return name.unicodeScalars.allSatisfy { scalar in
            !scalar.isASCII || scalar == "_" || ("a" ... "z").contains(scalar) || ("A" ... "Z").contains(scalar) || ("0" ... "9").contains(scalar)
        }
    }
}
