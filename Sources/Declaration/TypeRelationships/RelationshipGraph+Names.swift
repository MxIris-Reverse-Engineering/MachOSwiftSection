import ObjCIndexing
import OrderedCollections

extension RelationshipGraph {
    /// The types `name` names: by runtime or mangled name, else by qualified
    /// name, else by the last component of it. The first of these that finds a
    /// type is the only one whose finds are returned.
    ///
    /// Every type is returned once, as its ``representative(of:preferring:)``,
    /// however many copies and sides of it the images hold. Two types of one
    /// name are both returned, in order of qualified name; a class and a
    /// protocol can share a runtime name, as `NSObject` does. A type the images
    /// only refer to is included, with no image path.
    ///
    /// - Parameter name: Compared exactly. A mangled name may carry the `$s`
    ///   its symbols begin with.
    public func types(named name: String) -> [RelatedType] {
        guard !name.isEmpty else { return [] }
        var types = typesWithRuntimeOrMangledName(name)
        if types.isEmpty {
            types = swiftTypes { $0.swiftTypes(withQualifiedName: name) }
        }
        if types.isEmpty {
            types = swiftTypes { $0.swiftTypes(withOwnName: name) }
        }
        return OrderedSet(types.map { representative(of: $0) }).sortedByQualifiedName()
    }

    private func typesWithRuntimeOrMangledName(_ name: String) -> [RelatedType] {
        // Classes and protocols are two namespaces: one can be declared while
        // the other is only referred to.
        var classes: [RelatedType] = []
        var protocols: [RelatedType] = []
        for (imagePath, tables) in tablesByImagePath {
            // Where two private generic classes share the name, both.
            if let classesWithoutClassObject = tables.swiftTable?.classesWithoutClassObject(named: name), !classesWithoutClassObject.isEmpty {
                classes += classesWithoutClassObject
            } else if tables.declaresClass(withRuntimeName: name) {
                classes.append(.objcClass(named: name, imagePath: imagePath))
            }
            if let protocolName = tables.swiftTable?.swiftProtocolName(ofObjCProtocolNamed: name),
               let swiftProtocol = tables.swiftTable?.declaredType(named: protocolName) {
                protocols.append(swiftProtocol)
            }
        }
        if let protocolCopy = objcProtocolCopy(named: name) {
            protocols.append(protocolCopy)
        }
        if classes.isEmpty, refersToObjCClass(named: name) {
            classes.append(.objcClass(named: name, imagePath: nil))
        }
        if protocols.isEmpty, refersToObjCProtocol(named: name) {
            protocols.append(.objcProtocol(named: name, imagePath: nil))
        }

        let mangledName = Self.mangledNameWithoutPrefix(name)
        return classes + protocols + swiftTypes { $0.swiftType(named: mangledName).map { [$0] } ?? [] }
    }

    /// The Swift types and protocols `find` picks among those the images
    /// declare and those they only refer to.
    private func swiftTypes(foundBy find: (RelatedTypeCatalog) -> [RelatedType]) -> [RelatedType] {
        let foundTypes = tablesByImagePath.values.compactMap(\.swiftTable).flatMap { find($0.types) }
        var types = foundTypes.filter { $0.imagePath != nil }
        // Two images can disagree on the kind of a type neither declares, and
        // `representative(of:)` turns a reference to a declared type into its
        // declaration: a reference is added for a name nothing else has.
        var foundNames = Set(types.map(\.name))
        for type in foundTypes where type.imagePath == nil && foundNames.insert(type.name).inserted {
            types.append(type)
        }
        return types
    }

    private static func mangledNameWithoutPrefix(_ name: String) -> String {
        for prefix in ["$s", "_$s"] where name.hasPrefix(prefix) {
            return String(name.dropFirst(prefix.count))
        }
        return name
    }

    // MARK: - References

    /// Whether a relationship of any image names the Objective-C class: as a
    /// superclass, at any distance, or as the class of a category or an
    /// extension.
    private func refersToObjCClass(named className: String) -> Bool {
        tablesByImagePath.values.contains { tables in
            if tables.swiftTable?.types.objcClassNames.contains(className) == true {
                return true
            }
            guard let objcTable = tables.objcTable else { return false }
            return !objcTable.categoryNames(ofClassNamed: className).isEmpty
                || objcTable.directSubclasses(ofClassNamed: className).contains { tables.isRecordedInObjC(classNamed: $0.className) }
                || objcTable.classNames.contains { objcTable.superclassNamesBeyondImage(ofClassNamed: $0).contains(className) && tables.isRecordedInObjC(classNamed: $0) }
                || objcTable.protocolNames.contains { protocolName in
                    objcTable.adopters(ofProtocolNamed: protocolName).contains { $0.className == className }
                }
        }
    }

    /// Whether a relationship of any image names the Objective-C protocol.
    private func refersToObjCProtocol(named protocolName: String) -> Bool {
        tablesByImagePath.values.contains { tables in
            if tables.swiftTable?.types.objcProtocolNames.contains(protocolName) == true {
                return true
            }
            guard let objcTable = tables.objcTable else { return false }
            return !objcTable.adopters(ofProtocolNamed: protocolName).isEmpty || !objcTable.refiningProtocolNames(ofProtocolNamed: protocolName).isEmpty
        }
    }
}
