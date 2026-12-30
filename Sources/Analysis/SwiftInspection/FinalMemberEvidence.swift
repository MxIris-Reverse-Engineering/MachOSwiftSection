import LegacySwiftMetadata
import MachOSwiftSection

/// When a class can testify that a member of it was declared `final`. The
/// declaration model and the dump both ask here, so the two cannot disagree.
extension Class {
    /// Whether a member of this class without a method descriptor is `final`:
    /// the evidence gate of the `final` recovery (evolution proposal 0006).
    ///
    /// Only a non-actor class with a vtable of its own can tell. An actor
    /// cannot be subclassed, and a class without a vtable is
    /// indistinguishable from a `final` one, so both stay unmarked.
    package func canRecoverFinalMembers(in machO: some MachOSwiftSectionRepresentableWithCache) -> Bool {
        canRecoverFinalMembers(unrecordedFacts: machO.unrecordedSwiftFacts)
    }

    /// As ``canRecoverFinalMembers(in:)``, for an image that says nothing of
    /// `unrecordedFacts`.
    ///
    /// Before Swift 5.0 a class had no table of what it overrides, so a member
    /// without a descriptor is `final` or an override, and only a class
    /// without a superclass rules the latter out — which no class is known to
    /// be where some superclasses could not be read. Before Swift 4.2 it had
    /// no vtable either, and nothing about a member can be told.
    package func canRecoverFinalMembers(unrecordedFacts: UnrecordedSwiftFacts) -> Bool {
        guard vTableDescriptorHeader != nil, !descriptor.isActor, !unrecordedFacts.contains(.virtualMethods) else { return false }
        guard unrecordedFacts.contains(.methodOverrides) else { return true }
        return !hasSuperclass && !unrecordedFacts.contains(.superclasses)
    }

    /// Either place a class refers to its superclass in counts: a rewritten
    /// class can have the one without the other.
    private var hasSuperclass: Bool {
        descriptor.hasResilientSuperclass || !descriptor.layout.superclassType.isNull
    }
}
