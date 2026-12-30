/// What the Swift metadata an ``ABISnapshot`` was frozen from has no place
/// for: the layouts from before Swift 5.0 leave out facts the later ones
/// record (evolution proposal `legacy-swift-metadata`). A comparison takes
/// what such a version does not show for unobservable, never for absent.
///
/// The snapshot's own copy of the facts the reader of such metadata reports,
/// so that this module stays free of the reader. Persisted by name, not by
/// raw value.
public struct ABIUnrecordedFacts: OptionSet, Sendable, Hashable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    /// The members a conformance is implemented by. The types it has for
    /// associated types are apart: ``associatedTypeWitnesses``.
    public static let conformanceWitnesses = Self(rawValue: 1 << 0)
    /// The requirements of protocols, associated types included.
    public static let protocolRequirements = Self(rawValue: 1 << 1)
    /// Constraints in the `where` clauses of generic types, of extensions and
    /// of conformances, all or some.
    public static let genericRequirements = Self(rawValue: 1 << 2)
    /// What a protocol's `where` clause says beyond its inherited protocols:
    /// its superclass, and the constraints on its associated types. No
    /// record holds any of it, so it takes no part in a comparison.
    public static let protocolConstraints = Self(rawValue: 1 << 3)
    /// The superclasses of some classes. No record holds a superclass, so it
    /// takes no part in a comparison.
    public static let superclasses = Self(rawValue: 1 << 4)
    /// The types of some stored properties and enum cases, or the properties
    /// and cases of some types altogether. Which ones is on the records:
    /// ``MemberRecord/hasUnrecordedType`` and
    /// ``ContainerSnapshot/hasUnrecordedFields``.
    public static let fieldTypes = Self(rawValue: 1 << 5)
    /// What some private types are declared in.
    public static let enclosingTypes = Self(rawValue: 1 << 6)
    /// The method tables of classes.
    public static let virtualMethods = Self(rawValue: 1 << 7)
    /// Which methods override one of a superclass. No record holds `override`
    /// or `final`; what does take part is ``namesInMethodTables``.
    public static let methodOverrides = Self(rawValue: 1 << 8)
    /// Which conformances Swift 5 counts as retroactive, in the keys of
    /// conformances and in the types that spell those of their arguments. See
    /// ``spelledInTypes``.
    public static let retroactiveConformances = Self(rawValue: 1 << 9)
    /// The names of some requirements of protocols. The requirements are there,
    /// as the slots of the witness table they take (`pwtslot:`). See
    /// ``ContainerSnapshot/namedRequirements``.
    public static let requirementNames = Self(rawValue: 1 << 10)
    /// Which closures a function takes may escape. A version without the fact
    /// spells every closure like one that may. See ``spelledInTypes``.
    public static let escapingClosures = Self(rawValue: 1 << 11)
    /// The types some conformances have for the associated types of their
    /// protocols.
    public static let associatedTypeWitnesses = Self(rawValue: 1 << 12)
}

extension ABIUnrecordedFacts {
    /// The facts an image without the names in its method tables is told by.
    ///
    /// Swift 5.0 gave every method descriptor a symbol, and with it an
    /// override table to the class. So a version without either fact cannot
    /// show a member nothing but its method descriptor names. That includes
    /// Swift 4.2, which has the method tables but no names for their entries:
    /// no library of macOS 10.14.3 has a method descriptor symbol, and in
    /// 10.14.4 some members of Foundation, Network and Dispatch have no other.
    static let namesInMethodTables: Self = [.virtualMethods, .methodOverrides]

    /// The facts a mangled name spells of the types in it. A version without
    /// one leaves it out of the names of members and of the types of fields,
    /// which are compared without it then: see ``ABIKey/without(_:)``.
    static let spelledInTypes: Self = [.retroactiveConformances, .escapingClosures]

    /// The facts a comparison goes without, in the order the reports list
    /// them, each as it completes "does not record …".
    private static let comparedFacts: [(facts: Self, description: String)] = [
        (.fieldTypes, "some stored properties, enum cases and their types"),
        (.genericRequirements, "the where clauses of generic types"),
        (.enclosingTypes, "what some private types are declared in"),
        (.protocolRequirements, "the requirements of protocols"),
        (.conformanceWitnesses, "which members implement a conformance"),
        (.associatedTypeWitnesses, "the types conformances have for associated types"),
        (.namesInMethodTables, "the names in the method tables of classes"),
        (.requirementNames, "the names of some protocol requirements"),
        (.retroactiveConformances, "which conformances Swift 5 counts as retroactive"),
        (.escapingClosures, "which closures may escape"),
    ]

    /// These facts as they complete "does not record …": `a, b or c`. `nil`
    /// when a comparison misses none of them.
    public var missingFromComparisons: String? {
        let descriptions = Self.comparedFacts.filter { !isDisjoint(with: $0.facts) }.map(\.description)
        guard let lastDescription = descriptions.last else { return nil }
        guard descriptions.count > 1 else { return lastDescription }
        return descriptions.dropLast().joined(separator: ", ") + " or " + lastDescription
    }
}

extension ABIUnrecordedFacts: Codable {
    private static let persistedNames: [(fact: Self, name: String)] = [
        (.conformanceWitnesses, "conformanceWitnesses"),
        (.protocolRequirements, "protocolRequirements"),
        (.genericRequirements, "genericRequirements"),
        (.protocolConstraints, "protocolConstraints"),
        (.superclasses, "superclasses"),
        (.fieldTypes, "fieldTypes"),
        (.enclosingTypes, "enclosingTypes"),
        (.virtualMethods, "virtualMethods"),
        (.methodOverrides, "methodOverrides"),
        (.retroactiveConformances, "retroactiveConformances"),
        (.requirementNames, "requirementNames"),
        (.escapingClosures, "escapingClosures"),
        (.associatedTypeWitnesses, "associatedTypeWitnesses"),
    ]

    public init(from decoder: any Decoder) throws {
        self = []
        var container = try decoder.unkeyedContainer()
        while !container.isAtEnd {
            let name = try container.decode(String.self)
            guard let persistedName = Self.persistedNames.first(where: { $0.name == name }) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown kind of unrecorded fact: \(name)")
            }
            insert(persistedName.fact)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.unkeyedContainer()
        for persistedName in Self.persistedNames where contains(persistedName.fact) {
            try container.encode(persistedName.name)
        }
    }
}
