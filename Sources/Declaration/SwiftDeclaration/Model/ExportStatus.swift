import MachOSwiftSection
import Demangling
import SwiftInspection

/// Whether a declaration's own descriptor symbol has an entry in the image's
/// export trie — the fact evolution proposal 0008 annotates with
/// (`// not exported`) and proposal 0016 filters on (`--exported-only`),
/// lifted onto the declaration model so a host can read it per declaration
/// without holding the Mach-O or reimplementing the verdict.
///
/// The non-verdict cases are deliberately distinct, because their scope is:
/// ``imageHasNoExportInformation`` is a fact about the IMAGE (no export
/// trie at all — nothing in it can be judged), while the others are facts
/// about one DECLARATION (the image's trie is fine; this declaration has no
/// symbol of its own to judge by). All of them mean "no verdict", and a
/// consumer must never read one as "not exported" — collapsing the first
/// would report every declaration of a `.o` file as unexported, and
/// collapsing ``declarationIsCImported`` would drop this image's public
/// extensions of the C types it uses.
///
/// The first two are rare on shipped binaries, and which images reach the
/// second depends on how they were stripped. An image that keeps its local
/// symbols carries one at every descriptor: over SwiftUICore (dyld shared
/// cache and iOS 18.5 simulator runtime), in-process libswiftCore and the
/// `SwiftFixture` fixture, all 8171 declarations resolved to ``exported``
/// or ``notExported``. One that does not — AppKit in the macOS 27.2 dyld
/// shared cache keeps only its exported, imported and `_symbolic` symbols —
/// has nothing at a non-exported descriptor, and every Swift type it
/// declares in an extension of an Objective-C class runs through an
/// extension context (`(extension in AppKit):__C.NSView`). Until the
/// remangling leg learned to spell an unconstrained extension context, about
/// 45 AppKit types got no verdict that way (evolution proposal
/// `export-verdict-without-local-symbols`).
public enum ExportStatus: Sendable, Hashable {
    /// The descriptor symbol is in the image's export trie.
    case exported

    /// The image has export information and this descriptor symbol is
    /// provably not in it — or the declaration has no symbol to judge by and
    /// is private, fileprivate or local, itself or a declaration it is nested
    /// in, which the compiler never exports (evolution proposal
    /// `export-verdict-without-local-symbols`).
    case notExported

    /// The image carries no export information whatsoever (an `.o` object
    /// file, a static-library product — anything without an export trie).
    /// Image-level: no declaration of this image can be judged.
    case imageHasNoExportInformation

    /// The image has export information, but no trustworthy symbol name
    /// could be produced for this declaration's descriptor, so it is not
    /// judged. Today's only source is a declaration that is neither private
    /// nor local, in an image that keeps no symbol at its descriptor, whose
    /// context chain runs through a constrained `extension` — see
    /// `DescriptorExportVerdict.descriptorSymbolName(for:descriptorKind:)`.
    case descriptorSymbolNameUnresolvable

    /// The declaration has no symbol of its own to judge by: an `@objc`
    /// protocol declared in Swift gets no protocol descriptor, and its
    /// Objective-C protocol record is never exported (evolution proposal
    /// `swift-declared-objc-protocols`). Not judged — unless the protocol is
    /// private, or nested in a private type: its private discriminator says
    /// that no other file, let alone another image, can name it, and it is
    /// ``notExported``.
    case declarationHasNoSymbol

    /// The declaration is imported from C or Objective-C (`__C.CGSize`, or
    /// a `__C_Synthesized` type the importer makes up), and the descriptor
    /// in this image is not the declaration's own: the compiler gives a
    /// Clang declaration non-unique linkage, so every module that uses the
    /// type emits a copy of its descriptor and none exports it. That says
    /// nothing about whether the type can be used from outside — this
    /// image's extensions of it can be public API
    /// (`extension CGSize: VectorArithmetic` in SwiftUI). Not judged
    /// (evolution proposal `exported-only-marking-mode`).
    case declarationIsCImported
}

extension ExportStatus {
    /// The tri-state projection, shaped exactly like
    /// `SwiftSymbolIndexStore.isExported(name:in:)`: `nil` for every non-verdict
    /// case. Use it where the caller only distinguishes "provably not
    /// exported" from everything else.
    public var isExported: Bool? {
        switch self {
        case .exported: true
        case .notExported: false
        case .imageHasNoExportInformation, .descriptorSymbolNameUnresolvable, .declarationHasNoSymbol, .declarationIsCImported: nil
        }
    }

    /// The one condition filtering and annotation may act on: a definitive
    /// negative verdict. Every other case keeps the declaration.
    public var isDefinitelyNotExported: Bool {
        self == .notExported
    }
}

// MARK: - Resolution

extension ExportStatus {
    /// A type's or a protocol's status, ruled by its descriptor symbol
    /// (`…Mn`, `…Mp`). The descriptor is the one symbol every nominal type
    /// owns regardless of what else got exported: on the `SwiftFixture`
    /// fixture the exported `Mn` and `Ma` (metadata accessor) sets coincide
    /// exactly.
    package init(_ verdict: DescriptorExportVerdict) {
        switch verdict {
        case .exported: self = .exported
        case .notExported: self = .notExported
        case .imageHasNoExportInformation: self = .imageHasNoExportInformation
        case .symbolNameUnresolvable: self = .descriptorSymbolNameUnresolvable
        case .declarationIsCImported: self = .declarationIsCImported
        }
    }

    /// A Swift-declared `@objc` protocol's status. It has no protocol
    /// descriptor and its Objective-C protocol record is never exported, so
    /// its name is the only evidence there is: a private protocol, or one
    /// nested in a private type, is ``notExported`` (leg 3 of
    /// `DescriptorExportVerdict`); any other is ``declarationHasNoSymbol``.
    package static func resolve(
        forSwiftDeclaredObjCProtocolNamed protocolNameNode: NodeReference,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) -> ExportStatus {
        guard DescriptorExportVerdict.isPrivateOrLocal(protocolNameNode) else { return .declarationHasNoSymbol }
        return ExportStatus(DescriptorExportVerdict.verdictOnPrivateOrLocalDeclaration(in: machO))
    }
}
