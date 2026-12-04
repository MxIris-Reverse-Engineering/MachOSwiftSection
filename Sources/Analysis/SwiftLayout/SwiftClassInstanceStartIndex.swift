@_spi(Internals) import Demangling
@_spi(Internals) import SwiftInspection

/// The own `class_ro_t.instanceStart` of every statically-emitted Swift
/// class in an image's class list — where its stored properties start —
/// looked up by the name the class's descriptor demangles to.
///
/// A class's runtime name spells its private discriminator, so each class
/// is keyed by its name with it (`LayoutTypeNaming`'s); a descriptor that
/// still carries the discriminator finds exactly its own class. A stripped
/// image's descriptor may have lost it, and then falls back to the name
/// without it — answered only while no other class shares that name. One
/// key without the discriminator used to serve every class: of two files'
/// `private class Cell`, the one listed first kept the key, and the other
/// was laid out from its start (2026-12-04 codebase audit, finding 2).
struct SwiftClassInstanceStartIndex: Sendable {
    private var instanceStartsByDistinguishingName: [String: Int] = [:]
    private var instanceStartsByPlainName: [String: Int] = [:]
    /// The distinguishing name each plain name was first seen under; a
    /// second, different one makes the plain name ambiguous.
    private var distinguishingNamesByPlainName: [String: String] = [:]
    private var ambiguousPlainNames: Set<String> = []

    mutating func insert(instanceStart: Int, forClassWithRuntimeName runtimeName: String) {
        guard let classNode = NodeTypeNaming.swiftClassNode(fromRuntimeName: runtimeName),
              let distinguishingName = LayoutTypeNaming.nominalQualifiedName(of: classNode),
              let plainName = NodeTypeNaming.nominalQualifiedName(of: classNode)
        else { return }
        if instanceStartsByDistinguishingName[distinguishingName] == nil {
            instanceStartsByDistinguishingName[distinguishingName] = instanceStart
        }
        guard !ambiguousPlainNames.contains(plainName) else { return }
        if let knownDistinguishingName = distinguishingNamesByPlainName[plainName] {
            if knownDistinguishingName != distinguishingName {
                ambiguousPlainNames.insert(plainName)
                instanceStartsByPlainName[plainName] = nil
            }
            return
        }
        distinguishingNamesByPlainName[plainName] = distinguishingName
        instanceStartsByPlainName[plainName] = instanceStart
    }

    /// The instance start of the class whose descriptor demangles to
    /// `qualifiedName`, keyed as `LayoutTypeNaming` keys it: the class of
    /// exactly that name, else — a descriptor without its discriminator —
    /// the one class whose name without it is `qualifiedName`.
    subscript(qualifiedName: String) -> Int? {
        instanceStartsByDistinguishingName[qualifiedName] ?? instanceStartsByPlainName[qualifiedName]
    }
}
