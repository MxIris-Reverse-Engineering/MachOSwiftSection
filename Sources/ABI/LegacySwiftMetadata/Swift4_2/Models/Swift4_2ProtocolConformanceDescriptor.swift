import MachOBase
import MachOKit
import MachOSwiftSection
import SwiftStdlibToolbox

/// Followed by a reference to the module when the conformance is retroactive,
/// and by its ``Swift4_2GenericRequirementDescriptor``s.
@ResolvableLocatableLayoutWrapper
struct Swift4_2ProtocolConformanceDescriptor {
    struct Layout: LayoutProtocol {
        let protocolDescriptor: RelativeIndirectableRawPointer
        /// By the kind in the flags: a descriptor, a slot with the address of
        /// one, or a slot with the address of an Objective-C class.
        let conformingType: RelativeDirectRawPointer
        /// By another kind in the flags: the witness table, or a function
        /// returning it.
        let witnessTableOrAccessFunction: RelativeDirectRawPointer
        let flags: Swift4_2ConformanceFlags
    }
}

extension Swift4_2ProtocolConformanceDescriptor {
    /// The type that conforms, by the kind in the flags.
    func conformingType(in context: LegacyImageContext) throws -> Swift4_2Conformance.ConformingType {
        let image = context.image
        guard let target = try targetAddress(of: \.conformingType, in: context) else {
            throw UnreadableRecordError(reason: "it does not say which type conforms")
        }
        switch TypeReferenceKind(rawValue: layout.flags.typeReferenceKind) {
        case .directTypeDescriptor:
            return .context(target)
        case .indirectTypeDescriptor:
            switch try image.pointerSlot(at: target) {
            case .address(let contextAddress): return .context(contextAddress)
            case .symbol(let symbolName): return .externalSlot(target, symbolName: symbolName)
            case .null: throw UnreadableRecordError(reason: "the conforming type is behind a null pointer")
            }
        case .directObjCClassName:
            guard try !image.nullTerminatedBytes(at: target).isEmpty else {
                throw UnreadableRecordError(reason: "the name of the conforming class is empty")
            }
            return .objectiveCClassName(target)
        case .indirectObjCClass:
            guard try image.pointerSlot(at: target) != .null else {
                throw UnreadableRecordError(reason: "the conforming class is behind a null pointer")
            }
            return .objectiveCClass(slot: target)
        case nil:
            throw UnreadableRecordError(reason: "it refers to the conforming type in a way Swift 4.2 does not have, \(layout.flags.typeReferenceKind)")
        }
    }

    /// The module of a retroactive conformance, `nil` for any other.
    func retroactiveContext(in context: LegacyImageContext) throws -> Swift4_2Context.Parent? {
        guard layout.flags.isRetroactive else { return nil }
        let moduleReference: RelativeIndirectableRawPointer = try context.readElement(at: Int(end))
        let retroactiveContext = try Swift4_2Context.parent(referredToBy: moduleReference, at: end, in: context.image)
        if case .none = retroactiveContext {
            throw UnreadableRecordError(reason: "it does not say which module declares it")
        }
        return retroactiveContext
    }

    /// Where each constraint of a conditional conformance is. The lists of a
    /// damaged file may overlap, so the constraints are read one by one.
    func conditionalRequirementAddresses(in context: LegacyImageContext) throws -> [UInt64] {
        let retroactiveContextSize = layout.flags.isRetroactive ? MemoryLayout<RelativeIndirectableRawPointer>.size : 0
        return try Array(context.image.recordAddresses(
            at: end + UInt64(retroactiveContextSize),
            count: Int(layout.flags.conditionalRequirementCount),
            stride: Swift4_2GenericRequirementDescriptor.layoutSize
        ))
    }

    /// The witness table or the function returning it, by the kind in the
    /// flags.
    func witnessTableOrAccessFunctionAddress(in context: LegacyImageContext) throws -> UInt64? {
        try targetAddress(of: \.witnessTableOrAccessFunction, in: context)
    }
}

/// The low half means what it means in Swift 5, except for the first three
/// bits, which no longer mean anything there.
struct Swift4_2ConformanceFlags: Sendable, Equatable {
    let rawValue: UInt32

    init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    /// 0 for the witness table itself, 1 for a function returning it, 2 for
    /// one that takes the witness tables of the conditional requirements.
    @BitField(bits: 0..<3)
    var witnessTableReferenceKind: UInt8

    /// The numbers of Swift 5's `TypeReferenceKind`. 2 is reserved.
    @BitField(bits: 3..<6)
    var typeReferenceKind: UInt8

    @BitField(bits: 6)
    var isRetroactive: Bool

    @BitField(bits: 7)
    var isSynthesizedNonUnique: Bool

    @BitField(bits: 8..<16)
    var conditionalRequirementCount: UInt8
}
