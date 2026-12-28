/// A type one image declares, as a host's list shows it: once, however many
/// forms it has, with what the image nests in it and adds to it.
public struct DeclaredType: Hashable, Sendable, Codable {
    /// The form ``RelationshipGraph/representative(of:preferring:)`` chooses:
    /// a Swift class's Swift side, an `@objc` protocol's Objective-C one.
    public let type: RelatedType

    /// The same type's other side, ``RelationshipGraph/counterpart(of:)``;
    /// `nil` for a type with one side.
    public let counterpart: RelatedType?

    /// The unique names, `ClassName(CategoryName)`, of the image's categories
    /// on the class. Mostly empty: the linker merges a category on a class of
    /// the same image into the class.
    public let categoryNames: [String]

    /// The types and protocols declared in it, by its body or an extension.
    public let children: [DeclaredType]
}

/// Everything one image declares, and what it adds to other images' classes.
public struct DeclaredTypes: Hashable, Sendable, Codable {
    /// Those declared at the top level, and those declared in an extension of
    /// another image's type: first the Swift ones, in the order the image
    /// lists them, types before protocols, then the ones only Objective-C
    /// knows, classes before protocols. The order is not promised.
    ///
    /// A C type the image uses from Swift is among them, since the image has a
    /// descriptor of it, and so is every Objective-C protocol the image has a
    /// copy of: nothing says which image such a one comes from.
    public let types: [DeclaredType]

    /// The unique names, `ClassName(CategoryName)`, of the image's categories
    /// on classes other images declare, in the order the image lists them,
    /// class by class.
    public let categoryNamesOfOtherImagesClasses: [String]
}

extension RelationshipGraph {
    /// What the image at `imagePath` declares, on both sides of the language
    /// boundary; `nil` when the graph has neither of its tables. With one
    /// table only, what the other side alone knows is missing.
    ///
    /// Costs a pass over the image's types, so a host keeps the answer rather
    /// than asking again.
    public func declaredTypes(inImageAt imagePath: String) -> DeclaredTypes? {
        guard let tables = tablesByImagePath[imagePath] else { return nil }
        var listedObjCClassNames: Set<String> = []
        var listedObjCProtocolNames: Set<String> = []
        var attachedClassNames: Set<String> = []

        func categoryNames(ofClassKnownBy classNames: [String]) -> [String] {
            guard let objcTable = tables.objcTable else { return [] }
            attachedClassNames.formUnion(classNames)
            return classNames.flatMap(objcTable.categoryNames(ofClassNamed:))
        }

        let swiftTypes = tables.swiftTable?.declaredTypes ?? []
        var childIndicesByIndex: [Int: [Int]] = [:]
        for (index, swiftType) in swiftTypes.enumerated() {
            if let enclosingTypeIndex = swiftType.enclosingTypeIndex {
                childIndicesByIndex[enclosingTypeIndex, default: []].append(index)
            }
        }

        // Every declaration has one enclosing type at most, so what is reached
        // from the top level is a tree.
        func declaredType(at index: Int) -> DeclaredType {
            let type = swiftTypes[index].type
            let children = (childIndicesByIndex[index] ?? []).map(declaredType(at:))
            switch type.kind {
            case .swiftClass:
                let counterpart = counterpart(of: type)
                if let counterpart {
                    listedObjCClassNames.insert(counterpart.name)
                }
                let objcSideName = tables.swiftTable?.objcSideName(ofSwiftClassNamed: type.name)
                return DeclaredType(
                    type: type,
                    counterpart: counterpart,
                    categoryNames: categoryNames(ofClassKnownBy: [objcSideName].compactMap(\.self) + Self.classSymbols(ofClassNamed: type.name)),
                    children: children
                )
            case .swiftProtocol:
                guard let objcProtocol = counterpart(of: type) else {
                    return DeclaredType(type: type, counterpart: nil, categoryNames: [], children: children)
                }
                // Without a copy of the protocol there is nothing to read on
                // the Objective-C side, and the Swift one stands for it.
                guard tables.objcTable?.adoptedProtocolNames(ofProtocolNamed: objcProtocol.name) != nil else {
                    return DeclaredType(type: type, counterpart: objcProtocol, categoryNames: [], children: children)
                }
                listedObjCProtocolNames.insert(objcProtocol.name)
                return DeclaredType(type: objcProtocol, counterpart: type, categoryNames: [], children: children)
            case .swiftStruct,
                 .swiftEnum,
                 .objcClass,
                 .objcProtocol:
                return DeclaredType(type: type, counterpart: nil, categoryNames: [], children: children)
            }
        }

        var types = swiftTypes.indices.filter { swiftTypes[$0].enclosingTypeIndex == nil }.map(declaredType(at:))
        if let objcTable = tables.objcTable {
            // A class without a class object is the Swift class listed above,
            // under a name the host gave the table.
            for className in objcTable.classNames where !listedObjCClassNames.contains(className) && tables.isRecordedInObjC(classNamed: className) {
                types.append(DeclaredType(
                    type: .objcClass(named: className, imagePath: imagePath),
                    counterpart: nil,
                    categoryNames: categoryNames(ofClassKnownBy: [className]),
                    children: []
                ))
            }
            for protocolName in objcTable.protocolNames where !listedObjCProtocolNames.contains(protocolName) {
                // A copy of a protocol another image declares in Swift is that
                // image's type, and pairs with it.
                let objcProtocol = RelatedType.objcProtocol(named: protocolName, imagePath: imagePath)
                types.append(DeclaredType(type: objcProtocol, counterpart: counterpart(of: objcProtocol), categoryNames: [], children: []))
            }
        }
        let categoryNamesOfOtherImagesClasses = (tables.objcTable?.categorizedClassNames ?? [])
            .filter { !attachedClassNames.contains($0) }
            .flatMap { tables.objcTable?.categoryNames(ofClassNamed: $0) ?? [] }
        return DeclaredTypes(types: types, categoryNamesOfOtherImagesClasses: categoryNamesOfOtherImagesClasses)
    }
}
