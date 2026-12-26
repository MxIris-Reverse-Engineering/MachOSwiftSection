import ObjCIndexing
import OrderedCollections

// One type can reach a graph in more than one form: a Swift class is also the
// Objective-C class it is registered as, and an Objective-C protocol has a
// copy in every image compiled against it. This is what tells which forms are
// the same type, and which of them stands for it.

extension RelationshipGraph {
    /// The type a node of the graph stands for `type` with: one copy of an
    /// Objective-C protocol, the Swift side of a Swift class, the Objective-C
    /// side of an `@objc` protocol.
    ///
    /// A class goes by its Swift side because that is the one its module and
    /// its conformances are known by, and an `@objc` protocol by its
    /// Objective-C side because its adopters and the protocols it refines are
    /// recorded in Objective-C metadata only.
    ///
    /// - Parameter imagePaths: Images whose copy of an Objective-C protocol is
    ///   chosen over the others'. Every image compiled against a protocol
    ///   carries a full copy, and nothing in an Objective-C one says which image
    ///   it comes from. Without a preference the copy is that of the image
    ///   declaring the protocol in Swift when there is one, else the first by
    ///   path.
    /// - Returns: `type` itself when no image of the graph declares it.
    public func representative(of type: RelatedType, preferring imagePaths: Set<String>? = nil) -> RelatedType {
        switch type.kind {
        case .objcClass:
            return declaredClass(withRuntimeName: type.name, inImageAt: type.imagePath) ?? type
        case .objcProtocol:
            return objcProtocolCopy(named: type.name, referencedFrom: swiftDeclaration(ofObjCProtocolNamed: type.name, inImageAt: type.imagePath)?.imagePath, preferring: imagePaths) ?? type
        case .swiftProtocol:
            guard let (declaredProtocol, table) = declaredSwiftType(named: type.name, inImageAt: type.imagePath) else { return type }
            guard let runtimeName = table.objcProtocolName(ofSwiftProtocolNamed: type.name) else { return declaredProtocol }
            // Without an Objective-C table there is nothing to read on the
            // other side.
            return objcProtocolCopy(named: runtimeName, referencedFrom: declaredProtocol.imagePath, preferring: imagePaths) ?? declaredProtocol
        case .swiftClass,
             .swiftStruct,
             .swiftEnum:
            return declaredSwiftType(named: type.name, inImageAt: type.imagePath)?.type ?? type
        }
    }

    /// The same class or protocol on the other side of the language boundary.
    ///
    /// `nil` for a type with one side only: a struct or enum, an Objective-C
    /// class or protocol not declared in Swift, a Swift protocol that is not
    /// `@objc`, and a Swift class without a class object, as a generic class.
    ///
    /// The counterpart's counterpart is the type again, unless the type is
    /// another image's copy of an `@objc` protocol: the Swift side is the
    /// declaring image's, and so is the Objective-C side it leads back to.
    public func counterpart(of type: RelatedType) -> RelatedType? {
        switch type.kind {
        case .objcClass:
            // The image's own class of that name answers even without a Swift
            // side: another image's can be a different class.
            guard let declaredClass = declaredClass(withRuntimeName: type.name, inImageAt: type.imagePath), declaredClass.kind != .objcClass else { return nil }
            return declaredClass
        case .objcProtocol:
            return swiftDeclaration(ofObjCProtocolNamed: type.name, inImageAt: type.imagePath)
        case .swiftClass:
            guard let table = declaredSwiftType(named: type.name, inImageAt: type.imagePath)?.table else { return nil }
            return table.objcClassName(ofSwiftClassNamed: type.name).map { .objcClass(named: $0, imagePath: table.imagePath) }
        case .swiftProtocol:
            guard let table = declaredSwiftType(named: type.name, inImageAt: type.imagePath)?.table else { return nil }
            return table.objcProtocolName(ofSwiftProtocolNamed: type.name).map { .objcProtocol(named: $0, imagePath: table.imagePath) }
        case .swiftStruct,
             .swiftEnum:
            return nil
        }
    }
}

// MARK: - Declarations

extension RelationshipGraph {
    /// What `answer` makes of the first image that has one about `name`, the
    /// image at `imagePath` before all others.
    private func firstAnswer<Answer>(about name: String, startingWithImageAt imagePath: String?, _ answer: (_ imagePath: String, _ tables: ImageTables) -> Answer?) -> Answer? {
        if let imagePath, let tables = tablesByImagePath[imagePath], let firstAnswer = answer(imagePath, tables) {
            return firstAnswer
        }
        for (otherImagePath, tables) in tables(recordingAnyOf: [name]) where otherImagePath != imagePath {
            if let firstAnswer = answer(otherImagePath, tables) {
                return firstAnswer
            }
        }
        return nil
    }

    /// The class the runtime knows as `runtimeName`, from the image at
    /// `imagePath` when it declares it, else from the first that does: its
    /// Swift side when the image pairs one, else its Objective-C side.
    ///
    /// A standalone file knows another image's Swift class by the symbol its
    /// class object is bound to instead, which names the Swift side.
    func declaredClass(withRuntimeName runtimeName: String, inImageAt imagePath: String? = nil) -> RelatedType? {
        if let mangledName = Self.mangledName(ofClassMetadataSymbol: runtimeName) {
            return declaredSwiftType(named: mangledName, inImageAt: imagePath)?.type
        }
        return firstAnswer(about: runtimeName, startingWithImageAt: imagePath) { imagePath, tables in
            if let swiftTable = tables.swiftTable,
               let swiftClass = swiftTable.swiftClassName(ofObjCClassNamed: runtimeName).flatMap(swiftTable.declaredType(named:)) {
                return swiftClass
            }
            guard tables.objcTable?.containsClass(named: runtimeName) == true else { return nil }
            return .objcClass(named: runtimeName, imagePath: imagePath)
        }
    }

    /// The symbol of a Swift class's metadata, which is its class object.
    static func classMetadataSymbol(ofClassNamed mangledName: String) -> String {
        "_$s\(mangledName)N"
    }

    static func mangledName(ofClassMetadataSymbol symbol: String) -> String? {
        guard symbol.hasPrefix("_$s"), symbol.hasSuffix("CN") else { return nil }
        return String(symbol.dropFirst("_$s".count).dropLast("N".count))
    }

    /// The Swift type or protocol with this mangled name and the table of the
    /// image declaring it, the image at `imagePath` asked first.
    func declaredSwiftType(named mangledName: String, inImageAt imagePath: String? = nil) -> (type: RelatedType, table: SwiftRelationshipTable)? {
        firstAnswer(about: mangledName, startingWithImageAt: imagePath) { _, tables in
            guard let swiftTable = tables.swiftTable, let type = swiftTable.declaredType(named: mangledName) else { return nil }
            return (type, swiftTable)
        }
    }

    /// The table recording what the class with this runtime name derives from
    /// and adopts, the image at `imagePath` asked first.
    func objcTable(declaringClassNamed runtimeName: String, inImageAt imagePath: String? = nil) -> ObjCRelationshipTable? {
        firstAnswer(about: runtimeName, startingWithImageAt: imagePath) { _, tables in
            tables.objcTable.flatMap { $0.containsClass(named: runtimeName) ? $0 : nil }
        }
    }

    /// The Swift side of an `@objc` protocol, from the image declaring it.
    private func swiftDeclaration(ofObjCProtocolNamed runtimeName: String, inImageAt imagePath: String?) -> RelatedType? {
        firstAnswer(about: runtimeName, startingWithImageAt: imagePath) { _, tables in
            guard let swiftTable = tables.swiftTable else { return nil }
            return swiftTable.swiftProtocolName(ofObjCProtocolNamed: runtimeName).flatMap(swiftTable.declaredType(named:))
        }
    }

    /// The type a relationship recorded by the image at `imagePath` names, as
    /// the graph knows it: the declaration, that image's before another's, or
    /// the bare name when no image declares the type. The name alone cannot
    /// tell two images' types apart, but an image means its own.
    func declaration(of type: RelatedType, referencedFrom imagePath: String?) -> RelatedType {
        switch type.kind {
        case .objcClass:
            return declaredClass(withRuntimeName: type.name, inImageAt: imagePath) ?? type
        case .objcProtocol:
            return objcProtocolCopy(named: type.name, referencedFrom: imagePath) ?? type
        case .swiftProtocol:
            // By qualified name only when no image declares the mangled one: a
            // qualified name cannot tell two private protocols apart.
            return declaredSwiftType(named: type.name, inImageAt: imagePath)?.type
                ?? firstAnswer(about: type.qualifiedName, startingWithImageAt: imagePath) { _, tables in
                    tables.swiftTable?.declaredProtocol(withQualifiedName: type.qualifiedName)
                }
                ?? type
        case .swiftClass,
             .swiftStruct,
             .swiftEnum:
            return declaredSwiftType(named: type.name, inImageAt: imagePath)?.type ?? type
        }
    }

    /// The mangled names by which the relationships of `swiftTable`'s image
    /// mean a Swift protocol: its own, and those that
    /// ``declaration(of:referencedFrom:)`` leads to it by the qualified name.
    func recordedNames(ofSwiftProtocol swiftProtocol: RelatedType, in swiftTable: SwiftRelationshipTable) -> [String] {
        [swiftProtocol.name] + swiftTable.referencedProtocols(withQualifiedName: swiftProtocol.qualifiedName)
            .filter { $0.name != swiftProtocol.name && declaration(of: $0, referencedFrom: swiftTable.imagePath).name == swiftProtocol.name }
            .map(\.name)
    }

    /// The names a class is recorded under, one for each side of the language
    /// boundary it is known to have.
    struct ClassNames {
        var mangledName: String?

        var runtimeName: String?

        /// What an Objective-C relationship can name the class. A standalone
        /// file knows another image's Swift class by the symbol of its metadata.
        var namesInObjCTables: [String] {
            [runtimeName, mangledName.map(RelationshipGraph.classMetadataSymbol(ofClassNamed:))].compactMap(\.self)
        }

        /// What a Swift conformance can name the class. A module that sees a
        /// Swift class through an Objective-C header knows its runtime name.
        var namesInSwiftTables: [String] {
            [mangledName, runtimeName].compactMap(\.self)
        }

        var allNames: [String] {
            Array(Set(namesInObjCTables + namesInSwiftTables))
        }
    }

    /// The names of a class, whichever side of it `type` is.
    func classNames(of type: RelatedType) -> ClassNames {
        let counterpartName = counterpart(of: type)?.name
        return type.kind == .objcClass
            ? ClassNames(mangledName: counterpartName, runtimeName: type.name)
            : ClassNames(mangledName: type.name, runtimeName: counterpartName)
    }

    /// The copy of an Objective-C protocol that stands for it, or `nil` when no
    /// image carries one.
    func objcProtocolCopy(named protocolName: String, referencedFrom referencingImagePath: String? = nil, preferring imagePaths: Set<String>? = nil) -> RelatedType? {
        let carrierImagePaths = tables(recordingAnyOf: [protocolName]).compactMap { imagePath, tables in
            tables.objcTable?.adoptedProtocolNames(ofProtocolNamed: protocolName) == nil ? nil : imagePath
        }
        return Self.preferredCarrierImagePath(among: carrierImagePaths, referencedFrom: referencingImagePath, preferring: imagePaths)
            .map { .objcProtocol(named: protocolName, imagePath: $0) }
    }

    /// The image whose copy of an Objective-C protocol stands for it: the one
    /// whose metadata named the protocol, when it carries a copy and is not
    /// outside the preferred images; then the first preferred one; then the
    /// first of all. `carrierImagePaths` is sorted.
    static func preferredCarrierImagePath(among carrierImagePaths: [String], referencedFrom referencingImagePath: String?, preferring imagePaths: Set<String>?) -> String? {
        if let referencingImagePath, carrierImagePaths.contains(referencingImagePath), imagePaths?.contains(referencingImagePath) ?? true {
            return referencingImagePath
        }
        return carrierImagePaths.first { imagePaths?.contains($0) ?? false } ?? carrierImagePaths.first
    }
}
