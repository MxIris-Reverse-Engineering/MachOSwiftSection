import Foundation

/// The versioned persistence envelope around an `ABISnapshot` — the on-disk
/// baseline format.
///
/// `ABISnapshot` itself stays pure ABI data (its `Equatable` means "same
/// ABI"); this wrapper adds what persistence needs: a **format version** and
/// optional **provenance**. The member key strings (`"field:"`, `"tag:N|"`,
/// `"|acc:"`, `"extbucket:"`, …) are the de-facto serialization format, so any
/// key-scheme change MUST bump ``currentFormatVersion`` — decoding then fails
/// with a typed, user-facing error instead of silently mis-diffing an old
/// baseline.
public struct ABISnapshotDocument: Sendable, Codable, Equatable {
    /// Bump on any change to the snapshot schema **or** to the `MemberRecord` /
    /// extension-bucket key scheme (see `MemberRecord` and
    /// `ABIDiffer.extensionBucketKey(for:)`).
    ///
    /// History:
    /// - 16: a snapshot records what its image's metadata has no place for
    ///   (`ABISnapshot.unrecordedFacts`), and with it which fields have no
    ///   type (`MemberRecord.hasUnrecordedType`), which types do not list
    ///   their fields (`ContainerSnapshot.hasUnrecordedFields`), which
    ///   members only a method descriptor names
    ///   (`MemberRecord.isNamedOnlyByMethodDescriptor`) and which places in
    ///   the witness table the named requirements of a protocol take
    ///   (`ContainerSnapshot.namedRequirements`) — what a comparison
    ///   with a file from before Swift 5.0 needs to tell a change from a fact
    ///   that was not written down (evolution proposal
    ///   `legacy-swift-metadata`). Key scheme unchanged; an older baseline of
    ///   a later file has none of the last two, and would report such members
    ///   as added, and requirements as removed, next to an older file.
    /// - 15: a variable of an extension of a type that is itself declared in a
    ///   constrained extension is filed under its own extension's constraints.
    ///   Members a type's body lost are recorded: an overload of
    ///   `init(rawValue:)`, `init(stringValue:)` or `init(intValue:)`, and a
    ///   private computed property sharing a stored one's name; and `==` of a
    ///   type in a generic context no longer appears in the body beside the
    ///   conformance's. An older baseline would misreport all of these.
    /// - 14: an image of a device's dyld shared cache is read with the names
    ///   the cache's `.symbols` file gives its local symbols (MachOKitExtensions
    ///   proposal `device-cache-local-symbols`): its private types gain their
    ///   discriminators, its unexported protocols' stripped witness-table slots
    ///   (`pwtslot:`) become named requirements, and members nothing exported
    ///   named are recorded. Key scheme unchanged; an older baseline of such an
    ///   image would misreport every private type and every such requirement as
    ///   removed and added.
    /// - 13: a property's SE-0400 init accessor is one of its accessors, so
    ///   the `|acc:` tag of a property with one gains `init` (evolution
    ///   proposal `init-accessor-recovery`). An older baseline, which never
    ///   saw the accessor, would report every such property as changed.
    /// - 12: a constrained existential in a field record (`any Boxed<Int>`) is
    ///   recorded as the existential type it stands for — the shape with its
    ///   generalization arguments substituted — instead of the symbolic
    ///   reference to the shape, which printed as the arguments alone (every
    ///   such field of `[Swift.Int]` read the same, whatever its protocol;
    ///   evolution proposal `existential-any`). Key scheme unchanged; an older
    ///   baseline would misreport every such field as changed.
    /// - 11: a class initializer of an optimized image whose only code is the
    ///   function signature specialization of its initializing entry point
    ///   (`…fcTf…`, what Swift 6.4's whole-module optimization leaves of an
    ///   internal class's initializer) is recorded, rebuilt from the
    ///   specialization, which the index used to drop. Key scheme unchanged;
    ///   an older baseline of such an image would misreport each as added.
    /// - 10: an image's extension containers also carry the members of its
    ///   own module's types that no definition in the image gathers, mangled
    ///   with no extension context (evolution proposal
    ///   `image-group-evolution`) — SwiftUI's members of the types SwiftUICore
    ///   defines under `@_originallyDefinedIn`, the static members of an
    ///   internal namespace whose type descriptor was stripped — which the
    ///   index used to drop. Key scheme unchanged; an older baseline of such
    ///   an image would misreport all of them as added.
    /// - 9: a snapshot records whether its image carries any local Swift
    ///   symbol (`ABISnapshot.hasLocalSwiftSymbols`), and each symbol-backed
    ///   member record whether the member is exported
    ///   (`MemberRecord.isExported`) — what an evolution or a diff needs to
    ///   tell a member an image stripped of its local symbols cannot show
    ///   from one that is gone (evolution proposal
    ///   `evolution-unobservable-presence`). Key scheme unchanged; an older
    ///   baseline would read as an image with local symbols and no export
    ///   verdicts, so every non-exported member of a stripped version would
    ///   report as removed again.
    /// - 8: a class or extension container carries the members whose only
    ///   symbol is their `@objc` thunk, and the initializers whose only
    ///   symbol is their initializing entry point (evolution proposal
    ///   `thunk-only-objc-members`) — what an optimized build leaves of a
    ///   member once the optimizer has inlined its other entry points, which
    ///   the index used to drop. Key scheme unchanged; an older baseline of
    ///   such an image would misreport all of them as added.
    /// - 7: a type declared in a function or closure body is keyed by the
    ///   compiler's name for it (`Visitor #1 in Holder.countValues()`), or by
    ///   the address of its anonymous context when the image records no name
    ///   (evolution proposal `local-type-context-names`) — no longer as a
    ///   member of the enclosing type, under which two methods' same-named
    ///   types shared one key. Key scheme unchanged; an older baseline would
    ///   misreport every local type, its members and its conformances as
    ///   removed and added, and a removed type is a breaking change.
    /// - 6: a class container of a stripped image carries the vtable members
    ///   whose only symbol is their method descriptor's `Tq` (evolution
    ///   proposal `interface-descriptor-only-vtable-members`) — the public
    ///   class methods and accessors of an image stripped of its local
    ///   symbols (AppKit in the OS dyld shared cache), which the index used
    ///   to drop. Key scheme unchanged; an older baseline of such an image
    ///   would misreport all of them as added.
    /// - 5: `MemberRecord` gains the optional `hasDefaultImplementation`
    ///   verdict metadata (key scheme unchanged from v4 — the bump keeps
    ///   "one version, one schema" unambiguous; an older baseline would
    ///   silently degrade requirement-addition verdicts to the status rule).
    /// - 4: protocol containers carry stripped witness-table slots
    ///   (`pwtslot:` member records — an older baseline would misreport every
    ///   slot as added), and remangle-fallback keys became self-identifying
    ///   (`unmangled:` prefix — the prefix is part of the identity, so mixed
    ///   versions would mismatch every fallback key).
    /// - 3: extension containers split per (target, protocol, where clause,
    ///   retroactive) — new `extbucket:` key scheme with `proto:`/`where:`/
    ///   `retro:` dimensions, `ContainerSnapshot` gains the structured
    ///   attribution fields, and conformance containers carry
    ///   `assocwitness:` member records.
    /// - 2: enum-case payload keys fold in the `indirect` flag
    ///   (`tag:N|indirect|…`), so a version-1 baseline would silently miss
    ///   that transition.
    /// - 1: initial versioned format.
    public static let currentFormatVersion = 16

    public let formatVersion: Int
    public var provenance: ABIProvenance?
    public var snapshot: ABISnapshot

    public init(provenance: ABIProvenance? = nil, snapshot: ABISnapshot) {
        self.formatVersion = Self.currentFormatVersion
        self.provenance = provenance
        self.snapshot = snapshot
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let formatVersion = try container.decodeIfPresent(Int.self, forKey: .formatVersion) else {
            throw ABISnapshotDocumentError.missingFormatVersion
        }
        guard formatVersion == Self.currentFormatVersion else {
            throw ABISnapshotDocumentError.unsupportedFormatVersion(
                found: formatVersion,
                supported: Self.currentFormatVersion
            )
        }
        self.formatVersion = formatVersion
        self.provenance = try container.decodeIfPresent(ABIProvenance.self, forKey: .provenance)
        self.snapshot = try container.decode(ABISnapshot.self, forKey: .snapshot)
    }
}

extension ABISnapshotDocument {
    /// Decode a persisted baseline, validating the format version first so a
    /// stale or foreign file fails with a clear, typed error.
    public static func decode(from data: Data) throws -> ABISnapshotDocument {
        try ABIJSON.decoder().decode(ABISnapshotDocument.self, from: data)
    }

    /// Encode for persistence. Sorted keys + pretty printing make the encoding
    /// byte-stable for identical documents, so baselines diff cleanly in git.
    public func encoded() throws -> Data {
        try ABIJSON.encoder().encode(self)
    }
}

/// Decoding failures of the persisted baseline format.
public enum ABISnapshotDocumentError: Error, Equatable, CustomStringConvertible {
    /// The file has no `formatVersion` key — it is not an `ABISnapshotDocument`
    /// (or predates the versioned format).
    case missingFormatVersion
    /// The file was written by a different format version of the tool.
    case unsupportedFormatVersion(found: Int, supported: Int)

    public var description: String {
        switch self {
        case .missingFormatVersion:
            return "The file is not an ABI snapshot document (no formatVersion key)."
        case .unsupportedFormatVersion(let found, let supported):
            return "Unsupported ABI snapshot format version \(found) (this tool supports \(supported)). Regenerate the snapshot with this tool version."
        }
    }
}

/// The one JSON dialect every SwiftDiffing value speaks when persisted:
/// ISO-8601 dates, sorted keys, pretty printing. Shared by the snapshot
/// document codec and the CLI's `--json` outputs so no two call sites drift.
public enum ABIJSON {
    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
