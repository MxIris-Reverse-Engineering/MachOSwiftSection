import MachOSwiftSection
@_spi(Internals) import SwiftInspection

/// The generic parameters of the declaration an accessor thunk belongs to —
/// an opaque type descriptor, or the type whose field record the thunk
/// stands in — so an argument the thunk reads out of its buffer can be named
/// as that parameter.
///
/// The thunk receives one pointer: the owner's generic-argument buffer, laid
/// out as IRGen's `enumerateGenericSignatureRequirements` emits and the
/// runtime stores it — one length word per pack shape class, then every key
/// type parameter in signature order, then every key witness table.
/// `genericParameterKeyFlagsByDepth` records, per depth, which parameters
/// take a key argument, which is what maps the k-th word back to a
/// `(depth, index)`; `packShapeClassCount` is how many words come first.
public struct AccessorThunkOwnerLayout: Sendable, Hashable {
    public let genericParameterKeyFlagsByDepth: [[Bool]]
    /// The pack length words the buffer opens with. Counted from the first
    /// word instead, every parameter of an owner with a pack was read as its
    /// neighbour (2026-12-04 codebase audit, finding 6).
    public let packShapeClassCount: Int

    public init(genericParameterKeyFlagsByDepth: [[Bool]], packShapeClassCount: Int = 0) {
        self.genericParameterKeyFlagsByDepth = genericParameterKeyFlagsByDepth
        self.packShapeClassCount = packShapeClassCount
    }

    /// No knowledge of the owner: every argument read is unnameable.
    public static let unknown = AccessorThunkOwnerLayout(genericParameterKeyFlagsByDepth: [])

    /// The layout of an owner's generic context split into depths by
    /// `depthLayout` (`GenericParameterDepthLayout.make(for:ownedBy:in:)`);
    /// `nil` — a non-generic owner — yields an empty layout.
    public init<Header>(genericContext: TargetGenericContext<Header>?, depthLayout: GenericParameterDepthLayout) {
        guard let genericContext, let flagsByDepth = depthLayout.grouped(genericContext.parameters.map(\.hasKeyArgument)) else {
            self.init(genericContext: genericContext)
            return
        }
        self.init(genericParameterKeyFlagsByDepth: flagsByDepth, packShapeClassCount: Self.packShapeClassCount(of: genericContext))
    }

    /// The layout a descriptor's generic context describes, read from the
    /// context alone; `nil` — a non-generic owner — yields an empty layout.
    ///
    /// Without the owner's descriptor the depths come from the parent chain,
    /// which gets one shape wrong: an extension ancestor that spans several
    /// depths (`extension Outer.SecondMiddle where …`) counts as one. Prefer
    /// `init(genericContext:depthLayout:)`.
    public init<Header>(genericContext: TargetGenericContext<Header>?) {
        guard let genericContext else {
            self.init(genericParameterKeyFlagsByDepth: [])
            return
        }
        // `parentParameters` is cumulative per generic ancestor, so each
        // depth's own parameters are the tail past the previous depth's
        // count; the innermost depth is `currentParameters`. An ancestor
        // that adds nothing — a type that is generic only because it is
        // nested in one — opens no depth.
        var flagsByDepth: [[Bool]] = []
        var previousCount = 0
        for parentParameters in genericContext.parentParameters where parentParameters.count > previousCount {
            flagsByDepth.append(parentParameters.dropFirst(previousCount).map(\.hasKeyArgument))
            previousCount = parentParameters.count
        }
        let ownParameters = genericContext.currentParameters
        if !ownParameters.isEmpty {
            flagsByDepth.append(ownParameters.map(\.hasKeyArgument))
        }
        self.init(genericParameterKeyFlagsByDepth: flagsByDepth, packShapeClassCount: Self.packShapeClassCount(of: genericContext))
    }

    private static func packShapeClassCount<Header>(of genericContext: TargetGenericContext<Header>) -> Int {
        Int(genericContext.typePackHeader?.layout.numShapeClasses ?? 0)
    }

    /// The `(depth, index)` of the parameter the `keyArgumentIndex`-th word
    /// of the argument buffer carries, or `nil` when the index is past the
    /// type parameters (a witness table), before them (a pack's length), or
    /// the layout is unknown.
    public func genericParameterPosition(ofKeyArgumentAt keyArgumentIndex: Int) -> (depth: Int, index: Int)? {
        var remaining = keyArgumentIndex - packShapeClassCount
        guard remaining >= 0 else { return nil }
        for (depth, flags) in genericParameterKeyFlagsByDepth.enumerated() {
            for (index, hasKeyArgument) in flags.enumerated() where hasKeyArgument {
                if remaining == 0 { return (depth: depth, index: index) }
                remaining -= 1
            }
        }
        return nil
    }
}
