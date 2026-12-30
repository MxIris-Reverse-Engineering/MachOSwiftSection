@_spi(Internals) import Demangling
import ObjCIndexing
import OrderedCollections
import SwiftInspection

// One type can reach a graph in more than one form: a Swift class is also the
// Objective-C class it is registered as, an Objective-C protocol has a copy in
// every image compiled against it, and a C type a descriptor in every image
// using it. This is what tells which forms are the same type, and which of them
// stands for it.

extension RelationshipGraph {
    /// The type a node of the graph stands for `type` with: one copy of an
    /// Objective-C protocol or of a type imported from C, the Swift side of a
    /// Swift class, the Objective-C side of an `@objc` protocol.
    ///
    /// A class goes by its Swift side because that is the one its module and
    /// its conformances are known by, and an `@objc` protocol by its
    /// Objective-C side because its adopters and the protocols it refines are
    /// recorded in Objective-C metadata only.
    ///
    /// - Parameter imagePaths: Images whose copy of an Objective-C protocol, or
    ///   of a type imported from C, is chosen over the others'. Every image
    ///   compiled against a protocol carries a full copy, and nothing in an
    ///   Objective-C one says which image it comes from. Without a preference
    ///   the copy is that of the image declaring the protocol in Swift when
    ///   there is one, else the first by path.
    /// - Returns: `type` itself when no image of the graph declares it.
    public func representative(of type: RelatedType, preferring imagePaths: Set<String>? = nil) -> RelatedType {
        switch type.kind {
        case .objcClass:
            return declaredClass(withRuntimeName: type.name, inImageAt: type.imagePath) ?? type
        case .objcProtocol:
            return representativeCopy(ofObjCProtocolNamed: type.name, preferring: imagePaths) ?? type
        case .swiftProtocol:
            guard let (declaredProtocol, table) = declaredSwiftType(named: type.name, inImageAt: type.imagePath) else { return type }
            guard let runtimeName = table.objcProtocolName(ofSwiftProtocolNamed: type.name) else { return declaredProtocol }
            // Without an Objective-C table there is nothing to read on the
            // other side.
            return representativeCopy(ofObjCProtocolNamed: runtimeName, preferring: imagePaths) ?? declaredProtocol
        case .swiftClass,
             .swiftStruct,
             .swiftEnum:
            guard let declaredType = declaredSwiftType(named: type.name, inImageAt: type.imagePath)?.type else { return type }
            return isImportedFromC(declaredType) ? importedTypeCopy(named: type.name, preferring: imagePaths) ?? declaredType : declaredType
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
            // side: another image's can be a different class. A class without a
            // class object has a name from its class data, and no such side.
            guard let declaredClass = declaredClass(withRuntimeName: type.name, inImageAt: type.imagePath), declaredClass.kind != .objcClass,
                  counterpart(of: declaredClass) != nil
            else { return nil }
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
    /// Swift side when the image has one, else its Objective-C side. A class
    /// without a class object has the Swift side alone.
    ///
    /// A standalone file knows another image's Swift class by a symbol instead,
    /// which names the Swift side.
    func declaredClass(withRuntimeName runtimeName: String, inImageAt imagePath: String? = nil) -> RelatedType? {
        if let mangledName = Self.mangledName(ofClassSymbol: runtimeName) {
            return declaredSwiftType(named: mangledName, inImageAt: imagePath)?.type
        }
        return firstAnswer(about: runtimeName, startingWithImageAt: imagePath) { imagePath, tables in
            if let swiftClass = tables.swiftTable?.swiftClass(onObjCSideNamed: runtimeName) {
                return swiftClass
            }
            guard tables.objcTable?.containsClass(named: runtimeName) == true else { return nil }
            return .objcClass(named: runtimeName, imagePath: imagePath)
        }
    }

    /// The symbols a standalone file can be bound to for another image's Swift
    /// class: that of its metadata, which is its class object, and that of its
    /// class stub, which stands in for the metadata of a class with a resilient
    /// ancestor. A Swift 4.2 compiler begins the former with `$S`, a 4.0 one
    /// with `_T0`, and neither has stubs.
    ///
    /// The `__TMC…` of Swift 3 is missing: it cannot be told from the name as
    /// text. ``mangledName(ofClassSymbol:)`` knows it, so such a class is found
    /// from its subclasses and categories, but does not list them.
    static func classSymbols(ofClassNamed mangledName: String) -> [String] {
        ["_$s\(mangledName)N", "_$s\(mangledName)Ms", "_$S\(mangledName)N", "__T0\(mangledName)N"]
    }

    /// The mangled name inside one of ``classSymbols(ofClassNamed:)``. Taken out
    /// as text: it is what the Swift tables are keyed by, and a query demangles
    /// nothing.
    ///
    /// But for the symbols of Swift 3 and 4.0, which are rare: those spell some
    /// names in another way, and are mangled anew.
    static func mangledName(ofClassSymbol symbol: String) -> String? {
        if symbol.hasPrefix("__T") {
            guard let classNode = NodeTypeNaming.swiftClassNode(fromRuntimeName: symbol) else { return nil }
            return try? mangleAsString(Node.createTransient(kind: .type, child: classNode))
        }
        // A runtime name can begin with the mangling prefix as well, though not
        // with the underscore of a symbol.
        guard symbol.hasPrefix("_"), symbol.isSwiftSymbol else { return nil }
        for symbolOperator in ["N", "Ms"] where symbol.hasSuffix("C\(symbolOperator)") {
            return String(symbol.stripManglePrefix.dropLast(symbolOperator.count))
        }
        return nil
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
    ///
    /// Everything an image records about a name is about the type this leads to
    /// from there. That keeps the types two images declare under one name apart:
    /// a list and the walk back from one of its types ask the same question.
    /// An image declaring no such type leads to the first by path that does,
    /// which need not be the one it links; a graph knows of no dependencies.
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
    /// `swiftProtocol` is what that gives for it.
    func recordedNames(ofSwiftProtocol swiftProtocol: RelatedType, in swiftTable: SwiftRelationshipTable) -> [String] {
        let sameNamedProtocols = swiftTable.referencedProtocols(withQualifiedName: swiftProtocol.qualifiedName).filter { $0.name != swiftProtocol.name }
        return ([swiftProtocol] + sameNamedProtocols)
            .filter { declaration(of: $0, referencedFrom: swiftTable.imagePath) == swiftProtocol }
            .map(\.name)
    }

    /// The names a class is recorded under, one for each side of the language
    /// boundary it is known on. A struct or enum has the mangled one only.
    struct TypeNames {
        var mangledName: String?

        var runtimeName: String?

        /// What a standalone file can know another image's Swift class by.
        var classSymbols: [String] = []

        /// What an Objective-C relationship can name the class.
        var namesInObjCTables: [String] {
            [runtimeName].compactMap(\.self) + classSymbols
        }

        /// What a Swift conformance can name the class. A module that sees a
        /// Swift class through an Objective-C header knows its runtime name.
        var namesInSwiftTables: [String] {
            [mangledName, runtimeName].compactMap(\.self)
        }

        var allNames: [String] {
            namesInSwiftTables + classSymbols
        }

        mutating func removeMangledName() {
            mangledName = nil
            classSymbols = []
        }
    }

    /// What an Objective-C table can know the class by: its runtime name, and
    /// for a Swift one the symbols a standalone file binds it by. Empty for a
    /// type that is no class.
    package func objcNames(ofClass type: RelatedType) -> [String] {
        switch type.kind {
        case .objcClass, .swiftClass: recordedNames(of: type).namesInObjCTables
        case .objcProtocol, .swiftProtocol, .swiftStruct, .swiftEnum: []
        }
    }

    private func recordedNames(of type: RelatedType) -> TypeNames {
        switch type.kind {
        case .objcClass:
            TypeNames(runtimeName: type.name)
        case .swiftClass:
            TypeNames(
                mangledName: type.name,
                runtimeName: declaredSwiftType(named: type.name, inImageAt: type.imagePath)?.table.objcSideName(ofSwiftClassNamed: type.name),
                classSymbols: Self.classSymbols(ofClassNamed: type.name)
            )
        case .objcProtocol,
             .swiftProtocol,
             .swiftStruct,
             .swiftEnum:
            TypeNames(mangledName: type.name)
        }
    }

    /// The images that have anything about a class, struct or enum, by path,
    /// each with the names by which it means this type and not the one another
    /// image declares under the same.
    ///
    /// Without their tables, which are left for the caller to look up one at a
    /// time: a walk asks this about every type it meets, and an Objective-C
    /// table is a dozen collections to copy.
    ///
    /// - Parameter type: As ``declaration(of:referencedFrom:)`` gives it.
    func recordingImages(of type: RelatedType) -> [(imagePath: String, names: TypeNames)] {
        let names = recordedNames(of: type)
        let imagePaths = nameIndex.imagePaths(recordingAnyOf: names.allNames)
        // Most names are declared once, and then nobody can mean another type.
        let isDeclaredElsewhere = imagePaths.contains { imagePath in
            imagePath != type.imagePath && tablesByImagePath[imagePath]?.declaresType(namedAnyOf: names) == true
        }
        // Nor is a type no image declares, which has nothing but its name.
        guard isDeclaredElsewhere, type.imagePath != nil, !isImportedFromC(type) else {
            return imagePaths.map { ($0, names) }
        }
        return imagePaths.map { imagePath in
            (imagePath, imagePath == type.imagePath ? names : self.names(names, meaning: type, inImageAt: imagePath))
        }
    }

    private func names(_ names: TypeNames, meaning type: RelatedType, inImageAt imagePath: String) -> TypeNames {
        var names = names
        if let mangledName = names.mangledName, let declaredType = declaredSwiftType(named: mangledName, inImageAt: imagePath)?.type, declaredType != type {
            names.removeMangledName()
        }
        if let runtimeName = names.runtimeName, let declaredClass = declaredClass(withRuntimeName: runtimeName, inImageAt: imagePath), declaredClass != type {
            names.runtimeName = nil
        }
        return names
    }

    /// Whether the type is a C one, as `CGPoint`: every image using it has a
    /// descriptor of it, as every image compiled against an Objective-C protocol
    /// has a copy, and which image one comes from tells nothing.
    func isImportedFromC(_ type: RelatedType) -> Bool {
        type.imagePath.flatMap { tablesByImagePath[$0]?.swiftTable?.isTypeImportedFromC(named: type.name) } ?? false
    }

    /// The copy of a C type that stands for it: the first by path among the
    /// preferred images, else the first of all.
    func importedTypeCopy(named mangledName: String, preferring imagePaths: Set<String>? = nil) -> RelatedType? {
        let copies = tables(recordingAnyOf: [mangledName]).compactMap { _, tables in tables.swiftTable?.declaredType(named: mangledName) }
        let preferredCopy = imagePaths.flatMap { imagePaths in copies.first { $0.imagePath.map(imagePaths.contains) ?? false } }
        return preferredCopy ?? copies.first
    }

    /// The copy that stands for an Objective-C protocol whoever asks. Two images
    /// can declare an `@objc` protocol under one name, as the two builds of
    /// WidgetKit in a macOS cache do: the runtime has one, and so has the graph.
    private func representativeCopy(ofObjCProtocolNamed runtimeName: String, preferring imagePaths: Set<String>?) -> RelatedType? {
        objcProtocolCopy(named: runtimeName, referencedFrom: swiftDeclaration(ofObjCProtocolNamed: runtimeName, inImageAt: nil)?.imagePath, preferring: imagePaths)
    }

    /// The copy of an Objective-C protocol that an image's mention of it leads
    /// to, or `nil` when no image carries one.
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
