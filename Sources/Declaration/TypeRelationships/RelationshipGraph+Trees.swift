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
    /// carries. A level lists the protocols in the order the metadata records
    /// them, the Objective-C ones of a Swift class after the Swift ones, and
    /// the superclass last, with its own ancestors underneath.
    ///
    /// The protocols of a type are those the image declaring it records; one
    /// that another image's extension or category adds is not listed. A
    /// superclass no image declares ends the tree;
    /// ``superclassChain(of:)`` names the ones above it as well.
    ///
    /// - Throws: `CancellationError` when the task is cancelled, and nothing
    ///   else.
    public func ancestors(of type: RelatedType) throws -> [RelationshipNode] {
        try Task.checkCancellation()
        let startingType = startingType(for: type)
        return try ancestorNodes(of: startingType, path: RelationshipWalkPath(startingAt: startingType))
    }

    /// The protocols a protocol refines, each with the ones it refines
    /// underneath, in the order the metadata records them.
    ///
    /// Answered for the side of the protocol that `type` is: the refinements
    /// of an `@objc` protocol are recorded for its Objective-C side only, which
    /// ``representative(of:preferring:)`` leads to.
    ///
    /// - Returns: Empty for a type that is not a protocol.
    /// - Throws: `CancellationError` when the task is cancelled, and nothing
    ///   else.
    public func refinedProtocols(of type: RelatedType) throws -> [RelationshipNode] {
        try Task.checkCancellation()
        guard type.kind == .objcProtocol || type.kind == .swiftProtocol else { return [] }
        let declaredProtocol = type.kind == .objcProtocol ? startingType(for: type) : declaredSwiftType(named: type.name, inImageAt: type.imagePath)?.type ?? type
        return try refinedProtocolNodes(of: declaredProtocol, path: RelationshipWalkPath(startingAt: declaredProtocol))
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
        guard type.kind == .objcProtocol, let imagePath = type.imagePath,
              tablesByImagePath[imagePath]?.objcTable?.adoptedProtocolNames(ofProtocolNamed: type.name) != nil
        else { return representative(of: type) }
        return type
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

    /// The protocols of a class, struct or enum. Adopting an Objective-C
    /// protocol leaves no Swift conformance record: a Swift class's are written
    /// into its class object.
    private func adoptedProtocolNodes(of type: RelatedType, path: RelationshipWalkPath) throws -> [RelationshipNode] {
        guard type.kind != .objcClass else {
            guard let objcTable = objcTable(declaringClassNamed: type.name, inImageAt: type.imagePath) else { return [] }
            return try protocolNodes(for: objcTable.adoptedProtocols(ofClassNamed: type.name), referencedFrom: objcTable.imagePath, path: path)
        }

        guard let swiftTable = declaredSwiftType(named: type.name, inImageAt: type.imagePath)?.table else { return [] }
        var adoptedProtocols = swiftTable.conformedProtocols(ofTypeNamed: type.name)
        if let runtimeName = swiftTable.objcClassName(ofSwiftClassNamed: type.name), let objcTable = tablesByImagePath[swiftTable.imagePath]?.objcTable {
            adoptedProtocols += objcTable.adoptedProtocols(ofClassNamed: runtimeName)
        }
        return try protocolNodes(for: adoptedProtocols, referencedFrom: swiftTable.imagePath, path: path)
    }

    private func refinedProtocolNodes(of type: RelatedType, path: RelationshipWalkPath) throws -> [RelationshipNode] {
        guard let imagePath = type.imagePath, let tables = tablesByImagePath[imagePath] else { return [] }
        let refinedProtocols: [RelatedType]
        if type.kind == .objcProtocol {
            refinedProtocols = (tables.objcTable?.adoptedProtocolNames(ofProtocolNamed: type.name) ?? []).map { .objcProtocol(named: $0, imagePath: nil) }
        } else {
            refinedProtocols = tables.swiftTable?.refinedProtocols(ofProtocolWithQualifiedName: type.qualifiedName) ?? []
        }
        return try protocolNodes(for: refinedProtocols, referencedFrom: imagePath, path: path)
    }

    /// The protocols the image at `imagePath` names, each with the ones it
    /// refines underneath. Which image names a protocol changes from node to
    /// node: a protocol's copy names the protocols it refines, not the class
    /// above it.
    private func protocolNodes(for protocols: [RelatedType], referencedFrom imagePath: String, path: RelationshipWalkPath) throws -> [RelationshipNode] {
        try protocols.compactMap { referencedProtocol in
            let declaredProtocol = declaration(of: referencedProtocol, referencedFrom: imagePath)
            guard let protocolPath = try path.descending(into: declaredProtocol) else { return nil }
            return try RelationshipNode(type: declaredProtocol, children: refinedProtocolNodes(of: declaredProtocol, path: protocolPath))
        }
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
            for (imagePath, tables) in tablesByImagePath {
                for protocolName in tables.objcTable?.refiningProtocolNames(ofProtocolNamed: type.name) ?? [] {
                    carrierImagePathsByProtocolName[protocolName, default: []].append(imagePath)
                }
            }
            for (protocolName, carrierImagePaths) in carrierImagePathsByProtocolName {
                let imagePath = Self.preferredCarrierImagePath(among: carrierImagePaths, referencedFrom: type.imagePath, preferring: nil)
                refiningProtocols.append(.objcProtocol(named: protocolName, imagePath: imagePath))
            }
        }
        for swiftTable in tablesByImagePath.values.compactMap(\.swiftTable) {
            if type.kind == .objcProtocol {
                refiningProtocols.append(contentsOf: swiftTable.protocols(refiningObjCProtocolNamed: type.name))
            } else {
                refiningProtocols.append(contentsOf: swiftTable.protocols(refiningSwiftProtocolWithQualifiedName: type.qualifiedName))
            }
        }
        return refiningProtocols.sortedByQualifiedName()
    }
}

extension ObjCRelationshipTable {
    /// The protocols the class itself adopts, for a graph to find a copy of.
    fileprivate func adoptedProtocols(ofClassNamed className: String) -> [RelatedType] {
        adoptedProtocolNames(ofClassNamed: className).map { .objcProtocol(named: $0, imagePath: nil) }
    }
}
