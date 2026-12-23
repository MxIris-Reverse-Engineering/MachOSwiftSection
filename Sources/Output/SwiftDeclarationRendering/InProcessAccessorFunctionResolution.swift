import Foundation
import MachOKit
import MachOSwiftSection
@_spi(Internals) import Demangling

/// The runtime's own answer for a witness an accessor thunk decides
/// (evolution proposal `offline-opaque-accessor-thunk-resolution`, follow-up
/// batch).
///
/// A kind-9 `accessorFunctionReference` means "call this function for the
/// metadata", and in-process that is exactly what the runtime does when the
/// program itself asks for the witness. So the whole witness is handed to
/// `swift_getTypeByMangledNameInContext` the way
/// `swift_getAssociatedTypeWitnessSlow` does it — with the conforming type's
/// descriptor as the context and its generic-argument area as the arguments
/// (the thunk reads that buffer, so it must be the real one, not null) — and
/// the runtime's answer is demangled back into a node.
///
/// Where the runtime answers, its type is the one taken: it is what the
/// program gets, reduced as far as the runtime reduces it. It answers for
/// THIS OS only, though, and there are two shapes it is not asked about. A
/// **generic conformer** has no metadata without arguments (measured on
/// SwiftUI: 13 of the 18 kind-9 witnesses — `Slider`, `Toggle`, `TextField`,
/// `Picker`, …). A **class conformer**'s generic-argument offset is not a
/// constant (the class overload of
/// `RuntimeFunctions.getTypeByMangledNameInContext(_:specializedFrom:in:)`
/// derives it from the descriptor's bounds); no measured kind-9 witness sits
/// on a class, so that leg is deliberately not wired. The other branch of an
/// availability check, and the type of a witness the runtime has no answer
/// for, are read from the file the thunk's image was loaded from
/// (``LoadedImageThunkAnswers``).
package enum InProcessAccessorFunctionResolution {
    /// The witness the runtime gives for `witnessMangledName`, or `nil` when
    /// the conforming type cannot be instantiated without arguments or is not
    /// a value type.
    package static func witnessNode(witnessMangledName: MangledName, conformingTypeName: MangledName, in machOImage: MachOImage) -> Node? {
        // `_mangledTypeName` — the way back from the runtime's answer to a
        // node, through `RuntimeTypeNameDemangling` — is macOS 11 / iOS 14
        // API, above this package's floor; without it there is no point in
        // asking the runtime at all.
        guard #available(macOS 11, iOS 14, tvOS 14, watchOS 7, *) else { return nil }
        guard let conformingType = try? RuntimeFunctions.getTypeByMangledNameInContext(conformingTypeName, in: machOImage) else { return nil }
        let metadataPointer = unsafeBitCast(conformingType, to: UnsafeRawPointer.self)
        // A class's first word is its isa pointer, which does not fit a
        // `MetadataKind`; the runtime makes the same "larger than the last
        // enumerated kind" test.
        let kindWord = metadataPointer.load(as: UInt.self)
        guard kindWord <= UInt(UInt32.max), let metadataKind = MetadataKind(rawValue: UInt32(kindWord)) else { return nil }

        let witnessType: Any.Type?
        do {
            switch metadataKind {
            case .struct:
                let metadata: StructMetadata = try metadataPointer.readWrapperElement()
                witnessType = try RuntimeFunctions.getTypeByMangledNameInContext(witnessMangledName, specializedFrom: metadata, in: machOImage)
            case .enum, .optional:
                let metadata: EnumMetadata = try metadataPointer.readWrapperElement()
                witnessType = try RuntimeFunctions.getTypeByMangledNameInContext(witnessMangledName, specializedFrom: metadata, in: machOImage)
            default:
                return nil
            }
        } catch {
            return nil
        }
        guard let witnessType else { return nil }
        return RuntimeTypeNameDemangling.node(forMetatype: witnessType)
    }

    /// The runtime's answer when the rewrite that made `resolved` met a thunk,
    /// the reader is in-process and the runtime has one; `resolved` itself
    /// otherwise.
    static func preferringRuntimeAnswer(
        to resolved: Node,
        hasMetAccessorThunk: Bool,
        witnessMangledName: MangledName,
        conformingTypeName: MangledName,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) -> Node {
        guard hasMetAccessorThunk, let machOImage = machO.asMachOImage else { return resolved }
        return witnessNode(witnessMangledName: witnessMangledName, conformingTypeName: conformingTypeName, in: machOImage) ?? resolved
    }
}

extension Node {
    /// ``resolveOpaqueType(in:spelling:reportingDegradationTo:)`` for an
    /// associated-type witness: in-process, a witness a thunk decides takes
    /// the runtime's answer where it has one (see
    /// ``InProcessAccessorFunctionResolution``).
    package func resolveOpaqueType(
        witnessMangledName: MangledName,
        conformingTypeName: MangledName,
        in machO: some MachOSwiftSectionRepresentableWithCache,
        spelling: OpaqueReferenceSpelling = .textualInterface,
        reportingDegradationTo reportDegradation: OpaqueTypeDegradationReporter? = nil
    ) throws -> Node {
        let candidateLedger = AccessorThunkCandidateLedger()
        let resolved = resolveOpaqueType(in: machO, spelling: spelling, rewriteState: OpaqueTypeRewriteState(reportDegradation: reportDegradation, candidateLedger: candidateLedger))
        return InProcessAccessorFunctionResolution.preferringRuntimeAnswer(
            to: resolved,
            hasMetAccessorThunk: candidateLedger.hasMetThunk,
            witnessMangledName: witnessMangledName,
            conformingTypeName: conformingTypeName,
            in: machO
        )
    }

    /// ``resolveOpaqueTypeCollectingConditionalCandidates(in:spelling:reportingDegradationTo:)``
    /// for an associated-type witness, with the runtime's answer taken as in
    /// ``resolveOpaqueType(witnessMangledName:conformingTypeName:in:spelling:reportingDegradationTo:)``.
    /// The candidates are the thunk's own either way: the runtime runs one
    /// branch and says nothing of the other.
    package func resolveOpaqueTypeCollectingConditionalCandidates(
        witnessMangledName: MangledName,
        conformingTypeName: MangledName,
        in machO: some MachOSwiftSectionRepresentableWithCache,
        spelling: OpaqueReferenceSpelling = .textualInterface,
        reportingDegradationTo reportDegradation: OpaqueTypeDegradationReporter? = nil
    ) -> OpaqueTypeResolution {
        let resolution = resolveOpaqueTypeCollectingConditionalCandidates(in: machO, spelling: spelling, reportingDegradationTo: reportDegradation)
        let node = InProcessAccessorFunctionResolution.preferringRuntimeAnswer(
            to: resolution.node,
            hasMetAccessorThunk: resolution.hasMetAccessorThunk,
            witnessMangledName: witnessMangledName,
            conformingTypeName: conformingTypeName,
            in: machO
        )
        guard node !== resolution.node else { return resolution }
        return OpaqueTypeResolution(node: node, conditionalCandidates: resolution.conditionalCandidates, projectedMembers: resolution.projectedMembers, hasMetAccessorThunk: true)
    }
}
