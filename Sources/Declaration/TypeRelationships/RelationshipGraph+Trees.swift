import ObjCIndexing
import OrderedCollections

// Every step away from a type, each level nested under the one before.

extension RelationshipGraph {
    // MARK: - Queries

    /// A class's superclasses and the protocols each level adopts, a protocol's
    /// refined protocols, or the protocols a struct or enum conforms to.
    ///
    /// Starts from the ``representative(of:preferring:)`` of `type`, or from
    /// the image's own copy when `type` is an Objective-C protocol its image
    /// carries. A level lists each protocol once: first those the image
    /// declaring the type records, in the order of the metadata and the
    /// Objective-C ones of a class after the Swift ones, then those the other
    /// images' extensions and categories add, by image path. The superclass is
    /// last, with its own ancestors underneath.
    ///
    /// A superclass no image declares ends the tree, with nothing but the
    /// protocols the images add to it underneath; ``superclassChain(of:)``
    /// names the ones above it as well.
    ///
    /// - Throws: `CancellationError` when the task is cancelled, and nothing
    ///   else.
    public func ancestors(of type: RelatedType) throws -> [RelationshipNode] {
        try Task.checkCancellation()
        let startingType = startingType(for: type)
        return try ancestorNodes(of: startingType, path: RelationshipWalkPath(startingAt: startingType))
    }

    /// The protocols a protocol refines, each with the ones it refines
    /// underneath, in the order the metadata records them. The same for either
    /// side of an `@objc` protocol, and the same as ``ancestors(of:)``.
    ///
    /// - Returns: Empty for a type that is not a protocol.
    /// - Throws: `CancellationError` when the task is cancelled, and nothing
    ///   else.
    public func refinedProtocols(of type: RelatedType) throws -> [RelationshipNode] {
        guard type.kind == .objcProtocol || type.kind == .swiftProtocol else {
            try Task.checkCancellation()
            return []
        }
        return try ancestors(of: type)
    }

    /// Every transitive subclass of a class, or every protocol refining a
    /// protocol, nested by level and each level by qualified name.
    ///
    /// Starts from the type ``ancestors(of:)`` starts from. A level lists what
    /// ``directSubclasses(of:)`` does, and a protocol refining the one above it
    /// once, however many images carry a copy.
    ///
    /// - Returns: Empty for a struct or enum.
    /// - Throws: `CancellationError` when the task is cancelled, and nothing
    ///   else.
    public func descendants(of type: RelatedType) throws -> [RelationshipNode] {
        try Task.checkCancellation()
        let startingType = startingType(for: type)
        return try descendantNodes(of: startingType, path: RelationshipWalkPath(startingAt: startingType))
    }

    /// The type a walk from `type` starts at. A caller that holds one image's
    /// copy of an Objective-C protocol chose it, so it is kept.
    private func startingType(for type: RelatedType) -> RelatedType {
        switch type.kind {
        case .objcProtocol:
            if let imagePath = type.imagePath, tablesByImagePath[imagePath]?.objcTable?.adoptedProtocolNames(ofProtocolNamed: type.name) != nil {
                return type
            }
            return representative(of: type)
        case .swiftProtocol:
            return representative(of: declaration(of: type, referencedFrom: type.imagePath))
        case .objcClass,
             .swiftClass,
             .swiftStruct,
             .swiftEnum:
            return representative(of: type)
        }
    }

    // MARK: - Ancestors

    private func ancestorNodes(of type: RelatedType, path: RelationshipWalkPath) throws -> [RelationshipNode] {
        switch type.kind {
        case .objcProtocol,
             .swiftProtocol:
            return try refinedProtocolNodes(of: type, path: path)
        case .objcClass,
             .swiftClass,
             .swiftStruct,
             .swiftEnum:
            var nodes = try adoptedProtocolNodes(of: type, path: path)
            if let superclass = superclass(of: type), let superclassPath = try path.descending(into: superclass) {
                try nodes.append(RelationshipNode(type: superclass, children: ancestorNodes(of: superclass, path: superclassPath)))
            }
            return nodes
        }
    }

    /// The protocols of a class, struct or enum: those the image declaring it
    /// records, then those the other images add. Adopting an Objective-C
    /// protocol leaves no Swift conformance record; it is written into the
    /// class object or into a category.
    private func adoptedProtocolNodes(of type: RelatedType, path: RelationshipWalkPath) throws -> [RelationshipNode] {
        let isClass = type.kind == .objcClass || type.kind == .swiftClass
        let names = isClass ? classNames(of: type) : ClassNames(mangledName: type.name)
        var nodes: [RelationshipNode] = []
        var listedProtocols: Set<RelationshipWalkPath.Identity> = []

        func appendProtocols(recordedBy tables: ImageTables, ofImageAt imagePath: String) throws {
            let isDeclaringImage = imagePath == type.imagePath
            var namesHere = names
            if !isDeclaringImage, let runtimeName = names.runtimeName, tables.declaresClass(withRuntimeName: runtimeName) {
                // The image means its own class by the name.
                namesHere.runtimeName = nil
            }

            var protocols: [RelatedType] = []
            if let swiftTable = tables.swiftTable {
                protocols += namesHere.namesInSwiftTables.flatMap(swiftTable.conformedProtocols(ofTypeNamed:))
            }
            if isClass, let objcTable = tables.objcTable {
                var protocolNames: [String] = []
                if isDeclaringImage, let runtimeName = namesHere.runtimeName {
                    protocolNames += objcTable.adoptedProtocolNames(ofClassNamed: runtimeName)
                }
                protocolNames += namesHere.namesInObjCTables.flatMap(objcTable.categoryAdoptedProtocolNames(ofClassNamed:))
                protocols += protocolNames.map { .objcProtocol(named: $0, imagePath: nil) }
            }
            nodes += try protocolNodes(for: protocols, referencedFrom: imagePath, path: path, listing: &listedProtocols)
        }

        if let declaringImagePath = type.imagePath, let tables = tablesByImagePath[declaringImagePath] {
            try appendProtocols(recordedBy: tables, ofImageAt: declaringImagePath)
        }
        for (imagePath, tables) in tables(recordingAnyOf: isClass ? names.allNames : [type.name]) where imagePath != type.imagePath {
            try appendProtocols(recordedBy: tables, ofImageAt: imagePath)
        }
        return nodes
    }

    private func refinedProtocolNodes(of type: RelatedType, path: RelationshipWalkPath) throws -> [RelationshipNode] {
        guard let imagePath = type.imagePath, let tables = tablesByImagePath[imagePath] else { return [] }
        let refinedProtocols: [RelatedType]
        if type.kind == .objcProtocol {
            refinedProtocols = (tables.objcTable?.adoptedProtocolNames(ofProtocolNamed: type.name) ?? []).map { .objcProtocol(named: $0, imagePath: nil) }
        } else {
            refinedProtocols = tables.swiftTable?.refinedProtocols(ofProtocolNamed: type.name) ?? []
        }
        var listedProtocols: Set<RelationshipWalkPath.Identity> = []
        return try protocolNodes(for: refinedProtocols, referencedFrom: imagePath, path: path, listing: &listedProtocols)
    }

    /// The protocols the image at `imagePath` names, each with the ones it
    /// refines underneath. Which image names a protocol changes from node to
    /// node: a protocol's copy names the protocols it refines, not the class
    /// above it.
    ///
    /// - Parameter listedProtocols: The protocols the level has already, which
    ///   are left out; those added join them.
    private func protocolNodes(
        for protocols: [RelatedType],
        referencedFrom imagePath: String,
        path: RelationshipWalkPath,
        listing listedProtocols: inout Set<RelationshipWalkPath.Identity>
    ) throws -> [RelationshipNode] {
        var nodes: [RelationshipNode] = []
        for referencedProtocol in protocols {
            let declaredProtocol = declaration(of: referencedProtocol, referencedFrom: imagePath)
            guard listedProtocols.insert(RelationshipWalkPath.Identity(declaredProtocol)).inserted,
                  let protocolPath = try path.descending(into: declaredProtocol)
            else { continue }
            try nodes.append(RelationshipNode(type: declaredProtocol, children: refinedProtocolNodes(of: declaredProtocol, path: protocolPath)))
        }
        return nodes
    }

    // MARK: - Descendants

    private func descendantNodes(of type: RelatedType, path: RelationshipWalkPath) throws -> [RelationshipNode] {
        let descendants = switch type.kind {
        case .objcClass, .swiftClass: directSubclasses(of: type)
        case .objcProtocol, .swiftProtocol: refiningProtocols(of: type)
        case .swiftStruct, .swiftEnum: [RelatedType]()
        }
        return try descendants.compactMap { descendant in
            guard let descendantPath = try path.descending(into: descendant) else { return nil }
            return try RelationshipNode(type: descendant, children: descendantNodes(of: descendant, path: descendantPath))
        }
    }

    /// The protocols refining `type`, by qualified name. A Swift protocol can
    /// refine an Objective-C one, never the other way round.
    private func refiningProtocols(of type: RelatedType) -> [RelatedType] {
        var refiningProtocols: OrderedSet<RelatedType> = []
        if type.kind == .objcProtocol {
            // Every image carrying a refining protocol reports it.
            var carrierImagePathsByProtocolName: OrderedDictionary<String, [String]> = [:]
            for (imagePath, tables) in tables(recordingAnyOf: [type.name]) {
                for protocolName in tables.objcTable?.refiningProtocolNames(ofProtocolNamed: type.name) ?? [] {
                    carrierImagePathsByProtocolName[protocolName, default: []].append(imagePath)
                }
            }
            for (protocolName, carrierImagePaths) in carrierImagePathsByProtocolName {
                let imagePath = Self.preferredCarrierImagePath(among: carrierImagePaths, referencedFrom: type.imagePath, preferring: nil)
                refiningProtocols.append(.objcProtocol(named: protocolName, imagePath: imagePath))
            }
        }
        for (_, tables) in tables(recordingAnyOf: [type.name, type.qualifiedName]) {
            guard let swiftTable = tables.swiftTable else { continue }
            if type.kind == .objcProtocol {
                refiningProtocols.append(contentsOf: swiftTable.protocols(refiningObjCProtocolNamed: type.name))
            } else {
                refiningProtocols.append(contentsOf: recordedNames(ofSwiftProtocol: type, in: swiftTable).flatMap(swiftTable.protocols(refiningSwiftProtocolNamed:)))
            }
        }
        return refiningProtocols.sortedByQualifiedName()
    }
}
