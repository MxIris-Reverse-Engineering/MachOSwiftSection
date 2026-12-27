import ObjCIndexing
import OrderedCollections

// One step away from a type: the classes deriving from it, the types
// conforming to it, and the one line of its superclasses.

extension RelationshipGraph {
    // MARK: - Lists

    /// The classes whose superclass is `type`, by qualified name.
    ///
    /// The same for either side of a class: read from the class objects of the
    /// images and from their Swift metadata, which also has the classes without
    /// a class object, as a generic one. A class without the Swift side its
    /// class object promises is left out, as when its image has no Swift table.
    ///
    /// Where two images declare a class of this name, each has the subclasses
    /// whose own superclass it is.
    ///
    /// - Returns: Empty for a type that is not a class, and for Swift's own root
    ///   class, which is nobody's superclass here.
    public func directSubclasses(of type: RelatedType) -> [RelatedType] {
        guard type.kind == .objcClass || type.kind == .swiftClass, type.name != Self.swiftRootClassName else { return [] }
        var subclasses: OrderedSet<RelatedType> = []
        for (imagePath, names) in recordingImages(of: declaration(of: type, referencedFrom: type.imagePath)) {
            guard let tables = tablesByImagePath[imagePath] else { continue }
            if let objcTable = tables.objcTable {
                let references = names.namesInObjCTables.flatMap(objcTable.directSubclasses(ofClassNamed:)).filter { tables.isRecordedInObjC(classNamed: $0.className) }
                subclasses.append(contentsOf: listedClasses(references, referencedFrom: imagePath))
            }
            if let swiftTable = tables.swiftTable {
                subclasses.append(contentsOf: names.mangledName.map(swiftTable.directSubclasses(ofSwiftClassNamed:)) ?? [])
                subclasses.append(contentsOf: names.runtimeName.map(swiftTable.directSubclasses(ofObjCClassNamed:)) ?? [])
            }
        }
        return keepingOneCopyOfImportedTypes(in: subclasses, preferringImageAt: type.imagePath).sortedByQualifiedName()
    }

    /// `types` with a single copy of every type imported from C: that of the
    /// image at `imagePath` when it is among them, else the first.
    private func keepingOneCopyOfImportedTypes(in types: OrderedSet<RelatedType>, preferringImageAt imagePath: String?) -> OrderedSet<RelatedType> {
        var copiesByName: [String: RelatedType] = [:]
        for type in types where isImportedFromC(type) && (copiesByName[type.name] == nil || type.imagePath == imagePath) {
            copiesByName[type.name] = type
        }
        guard !copiesByName.isEmpty else { return types }
        return types.filter { type in copiesByName[type.name].map { $0 == type } ?? true }
    }

    /// The types that declare a conformance to `type` themselves, by qualified
    /// name. A conformance to a protocol refining it does not count.
    ///
    /// The same for either side of an `@objc` protocol. A conformance that
    /// another image than the type's own adds, by a category or an extension,
    /// counts; a type no image of the graph declares is listed with no image
    /// path. Two cases are left out: a class without the Swift side its class
    /// object promises, as in ``directSubclasses(of:)``, and a Swift class that
    /// a standalone file's category knows by nothing but a symbol.
    ///
    /// - Returns: Empty for a type that is not a protocol.
    public func conformers(to type: RelatedType) -> [RelatedType] {
        switch type.kind {
        case .objcProtocol:
            return conformers(toObjCProtocolNamed: type.name)
        case .swiftProtocol:
            let swiftProtocol = declaration(of: type, referencedFrom: type.imagePath)
            if let objcProtocol = counterpart(of: swiftProtocol) {
                // Adopting an @objc protocol leaves no Swift conformance record.
                return conformers(toObjCProtocolNamed: objcProtocol.name)
            }
            var conformers: OrderedSet<RelatedType> = []
            // By the qualified name for images that spell the mangled one in
            // another way.
            for (imagePath, tables) in tables(recordingAnyOf: [swiftProtocol.name, swiftProtocol.qualifiedName]) {
                guard let swiftTable = tables.swiftTable else { continue }
                conformers.append(contentsOf: recordedNames(ofSwiftProtocol: swiftProtocol, in: swiftTable)
                    .flatMap(swiftTable.conformers(toProtocolNamed:))
                    .compactMap { listedType(for: $0, referencedFrom: imagePath) })
            }
            return keepingOneCopyOfImportedTypes(in: conformers, preferringImageAt: swiftProtocol.imagePath).sortedByQualifiedName()
        case .objcClass,
             .swiftClass,
             .swiftStruct,
             .swiftEnum:
            return []
        }
    }

    private func conformers(toObjCProtocolNamed runtimeName: String) -> [RelatedType] {
        var conformers: OrderedSet<RelatedType> = []
        for (imagePath, tables) in tables(recordingAnyOf: [runtimeName]) {
            if let objcTable = tables.objcTable {
                conformers.append(contentsOf: listedClasses(objcTable.adopters(ofProtocolNamed: runtimeName), referencedFrom: imagePath))
            }
            if let swiftTable = tables.swiftTable {
                conformers.append(contentsOf: swiftTable.adopters(ofObjCProtocolNamed: runtimeName))
            }
        }
        return conformers.sortedByQualifiedName()
    }

    private func listedClasses(_ references: [ObjCRelationshipTable.ClassReference], referencedFrom imagePath: String) -> [RelatedType] {
        references.compactMap { listedType(for: .objcClass(named: $0.className, imagePath: nil), referencedFrom: imagePath) }
    }

    /// What a list shows for a type that a relationship recorded by the image
    /// at `imagePath` names: its declaration, whichever image has it, or the
    /// bare name when none does.
    ///
    /// Not at all for a class object whose image does not give its Swift side.
    /// A list loses one row that way; an ancestor chain would lose every level
    /// above, so ``superclass(of:)`` falls back to the Objective-C side instead.
    /// Nor for a name that two classes without a class object share: an
    /// Objective-C table told of them keeps one, and does not say which. The
    /// Swift table of their image lists each of them where it belongs.
    private func listedType(for type: RelatedType, referencedFrom imagePath: String) -> RelatedType? {
        let declaredType = declaration(of: type, referencedFrom: imagePath)
        guard declaredType.kind == .objcClass else {
            guard type.kind == .objcClass, let declaringImagePath = declaredType.imagePath, let swiftTable = tablesByImagePath[declaringImagePath]?.swiftTable else { return declaredType }
            return swiftTable.classesWithoutClassObject(named: type.name).count > 1 ? nil : declaredType
        }
        if let declaringImagePath = declaredType.imagePath {
            let isSwiftClass = tablesByImagePath[declaringImagePath]?.objcTable?.isSwiftStableClass(named: declaredType.name) == true
            return isSwiftClass ? nil : declaredType
        }
        // A symbol is no name to give out; the image may know the class by a
        // proper one from its Swift metadata.
        guard let mangledName = Self.mangledName(ofClassSymbol: declaredType.name) else { return declaredType }
        return tablesByImagePath[imagePath]?.swiftTable?.referencedType(named: mangledName)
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
        var currentClass = startingType(for: type)
        var path = RelationshipWalkPath(startingAt: currentClass)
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
    ///
    /// A Swift class whose Swift metadata does not give one is asked by its
    /// class object: the reference can be unreadable, and the class would pass
    /// for a root class.
    func superclass(of type: RelatedType) -> RelatedType? {
        switch type.kind {
        case .objcClass:
            guard let objcTable = objcTable(declaringClassNamed: type.name, inImageAt: type.imagePath),
                  let superclassName = objcTable.superclassName(ofClassNamed: type.name),
                  superclassName != Self.swiftRootClassName
            else { return nil }
            return declaration(of: .objcClass(named: superclassName, imagePath: nil), referencedFrom: objcTable.imagePath)
        case .swiftClass:
            guard let swiftTable = declaredSwiftType(named: type.name, inImageAt: type.imagePath)?.table else { return nil }
            if let recordedSuperclass = swiftTable.superclass(ofClassNamed: type.name) {
                return declaration(of: recordedSuperclass, referencedFrom: swiftTable.imagePath)
            }
            return counterpart(of: type).flatMap { superclass(of: $0) }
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
