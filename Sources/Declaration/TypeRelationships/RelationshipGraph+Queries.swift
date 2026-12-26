import ObjCIndexing
import OrderedCollections

// One step away from a type: the classes deriving from it, the types
// conforming to it, and the one line of its superclasses.

extension RelationshipGraph {
    // MARK: - Lists

    /// The classes whose superclass is `type`, by qualified name.
    ///
    /// Answered for the side of the class that `type` is: an Objective-C class
    /// from the class objects of the images, a Swift class from their Swift
    /// metadata. A generic Swift class has no class object, so one deriving
    /// from an Objective-C class is not listed. A class without the Swift side
    /// its class object promises is left out, as when its image has no Swift
    /// table.
    ///
    /// - Returns: Empty for a type that is not a class.
    public func directSubclasses(of type: RelatedType) -> [RelatedType] {
        var subclasses: OrderedSet<RelatedType> = []
        switch type.kind {
        case .objcClass:
            var classNames = [type.name]
            if let swiftClass = counterpart(of: type) {
                // What a standalone file records for another image's class.
                classNames.append(Self.classMetadataSymbol(ofClassNamed: swiftClass.name))
            }
            for tables in tablesByImagePath.values {
                guard let objcTable = tables.objcTable else { continue }
                subclasses.append(contentsOf: classNames.flatMap(objcTable.directSubclasses(ofClassNamed:)).compactMap { listedClass($0, in: tables) })
            }
        case .swiftClass:
            for tables in tablesByImagePath.values {
                guard let swiftTable = tables.swiftTable else { continue }
                subclasses.append(contentsOf: swiftTable.directSubclasses(ofSwiftClassNamed: type.name))
            }
        case .objcProtocol,
             .swiftProtocol,
             .swiftStruct,
             .swiftEnum:
            break
        }
        return subclasses.sortedByQualifiedName()
    }

    /// The types that declare a conformance to `type` themselves, by qualified
    /// name. A conformance to a protocol refining it does not count.
    ///
    /// Answered for the side of the protocol that `type` is. The adopters of an
    /// `@objc` protocol are recorded for its Objective-C side only, which
    /// ``representative(of:preferring:)`` leads to. A conformance another image
    /// than the type's own declares is left out, by a category as well as by an
    /// extension.
    ///
    /// - Returns: Empty for a type that is not a protocol.
    public func conformers(to type: RelatedType) -> [RelatedType] {
        var conformers: OrderedSet<RelatedType> = []
        switch type.kind {
        case .objcProtocol:
            for tables in tablesByImagePath.values {
                guard let objcTable = tables.objcTable else { continue }
                conformers.append(contentsOf: objcTable.adopters(ofProtocolNamed: type.name).compactMap { listedClass($0, in: tables) })
            }
        case .swiftProtocol:
            let qualifiedName = declaredSwiftType(named: type.name, inImageAt: type.imagePath)?.type.qualifiedName ?? type.qualifiedName
            for tables in tablesByImagePath.values {
                guard let swiftTable = tables.swiftTable else { continue }
                conformers.append(contentsOf: swiftTable.conformers(toProtocolWithQualifiedName: qualifiedName).filter { $0.imagePath != nil })
            }
        case .objcClass,
             .swiftClass,
             .swiftStruct,
             .swiftEnum:
            break
        }
        return conformers.sortedByQualifiedName()
    }

    /// The class an Objective-C relationship of `tables`' image names, when
    /// that image declares it: by its Swift side if it is a Swift class, and
    /// not at all when that side is missing. A list loses one row that way; an
    /// ancestor chain would lose every level above, so ``superclass(of:)``
    /// falls back to the Objective-C side instead.
    private func listedClass(_ reference: ObjCRelationshipTable.ClassReference, in tables: ImageTables) -> RelatedType? {
        guard let objcTable = tables.objcTable, objcTable.containsClass(named: reference.className) else { return nil }
        if let swiftTable = tables.swiftTable,
           let swiftClass = swiftTable.swiftClassName(ofObjCClassNamed: reference.className).flatMap(swiftTable.declaredType(named:)) {
            return swiftClass
        }
        return reference.isSwiftStable ? nil : .objcClass(named: reference.className, imagePath: objcTable.imagePath)
    }

    // MARK: - Superclasses

    /// The class's superclasses, nearest first, across images and across the
    /// language boundary. A superclass no image declares keeps its name, and
    /// the ones above it are those the class object of the last declared class
    /// leads to. Such an Objective-C superclass goes by its runtime name, a
    /// Swift class's (`_TtC…`) included.
    ///
    /// Empty for a root class and for a type that is not a class. Swift's own
    /// root class is not counted among a Swift class's superclasses.
    ///
    /// - Throws: `CancellationError` when the task is cancelled, and nothing
    ///   else.
    public func superclassChain(of type: RelatedType) throws -> [RelatedType] {
        try Task.checkCancellation()
        var superclasses: [RelatedType] = []
        var currentClass = type
        var path = RelationshipWalkPath(startingAt: type)
        while let superclass = superclass(of: currentClass), let superclassPath = try path.descending(into: superclass) {
            superclasses.append(superclass)
            path = superclassPath
            guard superclass.imagePath != nil else {
                for recordedSuperclass in recordedSuperclasses(pastTheFirstOf: currentClass) {
                    guard let recordedPath = try path.descending(into: recordedSuperclass) else { break }
                    superclasses.append(recordedSuperclass)
                    path = recordedPath
                }
                break
            }
            currentClass = superclass
        }
        return superclasses
    }

    /// The superclass as the class's own metadata names it, with the image
    /// declaring it when there is one. `nil` for a root class, a class no image
    /// declares and a type that is not a class.
    func superclass(of type: RelatedType) -> RelatedType? {
        switch type.kind {
        case .objcClass:
            guard let objcTable = objcTable(declaringClassNamed: type.name, inImageAt: type.imagePath),
                  let superclassName = objcTable.superclassName(ofClassNamed: type.name)
            else { return nil }
            return declaration(of: .objcClass(named: superclassName, imagePath: nil), referencedFrom: objcTable.imagePath)
        case .swiftClass:
            guard let swiftTable = declaredSwiftType(named: type.name, inImageAt: type.imagePath)?.table,
                  let superclass = swiftTable.superclass(ofClassNamed: type.name)
            else { return nil }
            return declaration(of: superclass, referencedFrom: swiftTable.imagePath)
        case .objcProtocol,
             .swiftProtocol,
             .swiftStruct,
             .swiftEnum:
            return nil
        }
    }

    /// The superclasses above the nearest one that a class object leads to,
    /// nearest first: each class object points at its superclass's, whichever
    /// image declares it, up to the root. Empty for a Swift class without a
    /// class object.
    private func recordedSuperclasses(pastTheFirstOf type: RelatedType) -> [RelatedType] {
        let objcClass = type.kind == .objcClass ? type : counterpart(of: type)
        guard let objcClass, let objcTable = objcTable(declaringClassNamed: objcClass.name, inImageAt: objcClass.imagePath) else { return [] }

        var superclassNames: [String] = []
        var visitedClassNames: Set<String> = [objcClass.name]
        var currentClassName = objcClass.name
        while let superclassName = objcTable.superclassName(ofClassNamed: currentClassName), visitedClassNames.insert(superclassName).inserted {
            guard objcTable.containsClass(named: superclassName) else {
                superclassNames += objcTable.superclassNamesBeyondImage(ofClassNamed: currentClassName)
                break
            }
            superclassNames.append(superclassName)
            currentClassName = superclassName
        }
        return superclassNames.dropFirst()
            .prefix { $0 != Self.swiftRootClassName }
            .map { declaration(of: .objcClass(named: $0, imagePath: nil), referencedFrom: objcTable.imagePath) }
    }

    /// The runtime name of `Swift._SwiftObject`, which the class object of a
    /// Swift class without a superclass names as one.
    private static var swiftRootClassName: String { "_TtCs12_SwiftObject" }
}
