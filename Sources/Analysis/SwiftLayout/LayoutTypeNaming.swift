@_spi(Internals) import Demangling
import SwiftInspection

/// The names the layout engine keys its type, protocol, builtin-layout and
/// associated-type witness indexes on, and looks them up by.
///
/// `NodeTypeNaming`'s, with one difference: a private declaration keeps its
/// discriminator (`(Storage in _0F2B…)`). Every key and every lookup here
/// is demangled from a descriptor — a field type names a type of its own
/// image through a symbolic reference to the descriptor — so both sides
/// carry the discriminator or both lack it. Without it, two files'
/// same-named private types shared one key, and a field of one was laid out
/// as the other. Where neither side can recover the discriminator (a
/// stripped image), the two still share a name; the type index marks it
/// ambiguous rather than pick one (`ImageReference.ambiguousQualifiedTypeNames`).
///
/// The one index not keyed here is the Objective-C class list's
/// (`ImageReference.swiftClassInstanceStartsByQualifiedName`): a class's
/// runtime name always spells its discriminator, so it keys on the plain
/// name the descriptor side can always produce.
enum LayoutTypeNaming {
    static func nominalQualifiedName(of node: Node) -> String? {
        NodeTypeNaming.nominalQualifiedName(of: node, distinguishesPrivateDeclarations: true)
    }

    static func protocolQualifiedName(of node: Node) -> String? {
        NodeTypeNaming.protocolQualifiedName(of: node, distinguishesPrivateDeclarations: true)
    }

    static func declaredQualifiedName(of node: Node) -> String? {
        NodeTypeNaming.declaredQualifiedName(of: node, distinguishesPrivateDeclarations: true)
    }
}
