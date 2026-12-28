import OrderedCollections

/// The types and protocols one image's relationships name, each stored once.
///
/// A type is on either side of many relationships and a ``RelatedType`` is
/// four strings wide, so the relationships hold ``Position``s of a catalog,
/// and a `RelatedType` is put together when a query returns it.
struct RelatedTypeCatalog: Sendable {
    /// Where a catalog has a type. Means nothing to another catalog.
    ///
    /// Four bytes, the list in the lowest two bits: an enum with an index in
    /// each case takes eight, and a table holds tens of thousands.
    struct Position: Sendable {
        /// The lists a catalog keeps. Objective-C classes and protocols are two
        /// namespaces: `NSObject` is one of each.
        fileprivate enum List: Int32 {
            case swiftTypes
            case objcClasses
            case objcProtocols
        }

        private let rawValue: Int32

        fileprivate init(_ list: List, index: Int) {
            rawValue = Int32(index) << 2 | list.rawValue
        }

        fileprivate var list: List { List(rawValue: rawValue & 0b11)! }

        fileprivate var index: Int { Int(rawValue >> 2) }
    }

    /// What there is to a Swift type besides its mangled name, its image and
    /// its own name.
    private struct SwiftType {
        let kind: RelatedType.Kind

        let isImportedFromC: Bool

        /// Where in the catalog the type is that this one is declared in; -1
        /// for none. Four bytes, in what would be padding before the name.
        var enclosingTypeIndex: Int32 = -1

        let qualifiedName: String
    }

    /// The image declaring the first ``declaredTypeCount`` Swift types.
    private let imagePath: String

    private let declaredTypeCount: Int

    /// The mangled names of the types and protocols, those the image declares
    /// first. The mangled name of a type is never that of a protocol.
    private var swiftNames: OrderedSet<String> = []

    /// The rest about each, in the order of ``swiftNames``.
    private var swiftTypes: [SwiftType] = []

    /// The names Swift types are declared under, by index, where that is not
    /// the last component of the qualified name: mostly types declared in a
    /// function.
    private var ownNamesByIndex: [Int: String] = [:]

    /// The runtime names of the Objective-C classes a relationship names.
    private(set) var objcClassNames: OrderedSet<String>

    /// The runtime names of the Objective-C protocols a relationship names.
    private(set) var objcProtocolNames: OrderedSet<String>

    init(
        imagePath: String,
        declaredEntries: some Collection<SwiftRelationshipTable.Entry>,
        referencedEntries: some Collection<SwiftRelationshipTable.Entry>,
        objcClassNames: Set<String>,
        objcProtocolNames: Set<String>
    ) {
        self.imagePath = imagePath
        self.declaredTypeCount = declaredEntries.count
        self.objcClassNames = OrderedSet(uncheckedUniqueElements: objcClassNames)
        self.objcProtocolNames = OrderedSet(uncheckedUniqueElements: objcProtocolNames)
        // Growing by doubling would leave up to half of the room unused for as
        // long as the table lives.
        swiftNames.reserveCapacity(declaredEntries.count + referencedEntries.count)
        swiftTypes.reserveCapacity(declaredEntries.count + referencedEntries.count)
        for entry in declaredEntries { append(entry) }
        for entry in declaredEntries {
            guard let enclosingTypeName = entry.enclosingTypeName,
                  let index = swiftNames.firstIndex(of: entry.type.name),
                  let enclosingTypeIndex = swiftNames.firstIndex(of: enclosingTypeName)
            else { continue }
            swiftTypes[index].enclosingTypeIndex = Int32(enclosingTypeIndex)
        }
        for entry in referencedEntries { append(entry) }
    }

    private mutating func append(_ entry: SwiftRelationshipTable.Entry) {
        guard swiftNames.append(entry.type.name).inserted else { return }
        if Self.lastComponent(of: entry.type.qualifiedName) != entry.ownName {
            ownNamesByIndex[swiftTypes.count] = entry.ownName
        }
        swiftTypes.append(SwiftType(kind: entry.type.kind, isImportedFromC: entry.isImportedFromC, qualifiedName: entry.type.qualifiedName))
    }

    // MARK: - Types

    /// Where the catalog has `type`. One it does not have yet is added, as a
    /// type of another image.
    mutating func position(of type: RelatedType) -> Position {
        switch type.kind {
        case .objcClass:
            return Position(.objcClasses, index: objcClassNames.append(type.name).index)
        case .objcProtocol:
            return Position(.objcProtocols, index: objcProtocolNames.append(type.name).index)
        case .swiftClass,
             .swiftStruct,
             .swiftEnum,
             .swiftProtocol:
            if let index = swiftNames.firstIndex(of: type.name) {
                return Position(.swiftTypes, index: index)
            }
            append(SwiftRelationshipTable.Entry(type: type, ownName: type.qualifiedName))
            return Position(.swiftTypes, index: swiftNames.count - 1)
        }
    }

    func type(at position: Position) -> RelatedType {
        switch position.list {
        case .swiftTypes: swiftType(at: position.index)
        case .objcClasses: .objcClass(named: objcClassNames[position.index], imagePath: nil)
        case .objcProtocols: .objcProtocol(named: objcProtocolNames[position.index], imagePath: nil)
        }
    }

    private func swiftType(at index: Int) -> RelatedType {
        let swiftType = swiftTypes[index]
        return RelatedType(
            kind: swiftType.kind,
            name: swiftNames[index],
            qualifiedName: swiftType.qualifiedName,
            imagePath: index < declaredTypeCount ? imagePath : nil
        )
    }

    // MARK: - Swift Types

    /// The mangled names of the types and protocols the image declares, types
    /// first, each kind in the order the indexer lists it.
    var declaredNames: some RandomAccessCollection<String> {
        swiftNames.elements.prefix(declaredTypeCount)
    }

    /// The types and protocols of ``declaredNames``, each with the index of the
    /// one it is declared in.
    var declaredTypes: [(type: RelatedType, enclosingTypeIndex: Int?)] {
        (0 ..< declaredTypeCount).map { index in
            let enclosingTypeIndex = swiftTypes[index].enclosingTypeIndex
            return (swiftType(at: index), enclosingTypeIndex < 0 ? nil : Int(enclosingTypeIndex))
        }
    }

    /// The Swift type or protocol with this mangled name, with an image path
    /// when the image declares it.
    func swiftType(named mangledName: String) -> RelatedType? {
        swiftNames.firstIndex(of: mangledName).map(swiftType(at:))
    }

    func declaresSwiftType(named mangledName: String) -> Bool {
        swiftNames.firstIndex(of: mangledName).map { $0 < declaredTypeCount } ?? false
    }

    func isSwiftTypeImportedFromC(named mangledName: String) -> Bool {
        swiftNames.firstIndex(of: mangledName).map { swiftTypes[$0].isImportedFromC } ?? false
    }

    /// Those with this qualified name, the ones the image declares first.
    func swiftTypes(withQualifiedName qualifiedName: String) -> [RelatedType] {
        swiftTypes.indices.filter { swiftTypes[$0].qualifiedName == qualifiedName }.map(swiftType(at:))
    }

    /// Those declared under this name, whatever they are nested in, the ones
    /// the image declares first.
    func swiftTypes(withOwnName ownName: String) -> [RelatedType] {
        let indices = swiftTypes.indices.filter { index in
            // Most names are ruled out by their end, without looking for where
            // the last component begins.
            let qualifiedName = swiftTypes[index].qualifiedName
            return qualifiedName.hasSuffix(ownName)
                && Self.lastComponent(of: qualifiedName) == ownName
                && ownNamesByIndex[index] == nil
        }
        let separatelyNamedIndices = ownNamesByIndex.filter { $0.value == ownName }.map(\.key)
        return (indices + separatelyNamedIndices).sorted().map(swiftType(at:))
    }

    private static func lastComponent(of qualifiedName: String) -> Substring {
        guard let lastDotIndex = qualifiedName.utf8.lastIndex(of: UInt8(ascii: ".")) else { return qualifiedName[...] }
        return qualifiedName[qualifiedName.utf8.index(after: lastDotIndex)...]
    }
}

/// Lists of types, each filed under a name, back to back in one array: most
/// lists are short, and an array of its own costs each more than its types do.
struct RelatedTypeLists: Sendable {
    private var positionRangesByName: [String: Range<Int32>] = [:]

    private var positions: [RelatedTypeCatalog.Position] = []

    init(_ typesByName: [String: some Collection<RelatedType>], positionedIn catalog: inout RelatedTypeCatalog) {
        positions.reserveCapacity(typesByName.values.reduce(0) { $0 + $1.count })
        positionRangesByName = typesByName.mapValues { types in
            let startPosition = Int32(positions.count)
            for type in types {
                positions.append(catalog.position(of: type))
            }
            return startPosition ..< Int32(positions.count)
        }
    }

    /// The names with a list.
    var names: some Collection<String> { positionRangesByName.keys }

    /// The list filed under `name`, empty when there is none. `catalog` is the
    /// one the lists were made with.
    func types(under name: String, in catalog: RelatedTypeCatalog) -> [RelatedType] {
        guard let positionRange = positionRangesByName[name] else { return [] }
        return positions[Int(positionRange.lowerBound) ..< Int(positionRange.upperBound)].map { catalog.type(at: $0) }
    }
}
