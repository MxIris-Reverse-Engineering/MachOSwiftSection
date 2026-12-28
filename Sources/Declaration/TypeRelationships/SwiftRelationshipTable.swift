import FoundationToolbox
import MachOSwiftSection
import OrderedCollections
@_spi(Support) import SwiftIndexing
@_spi(Internals) import SwiftSymbols

/// What one image's Swift metadata says about how its types relate, and which
/// of its types are also Objective-C ones.
///
/// The Swift counterpart of `ObjCRelationshipTable`, and like it a table of
/// its own image only: a relationship can name a type another image declares.
/// It holds names and nothing of the image or its index, so the indexer it was
/// read from can go as soon as the table exists.
public struct SwiftRelationshipTable: Sendable {
    /// A type or protocol as reading an image finds it, declared by the image
    /// or only referred to by it.
    struct Entry: Sendable {
        let type: RelatedType

        /// The name the type is declared under, without what it is nested in.
        /// Not the end of its qualified name: that of a type declared in a
        /// function ends with the function's signature.
        let ownName: String

        /// Whether the type is one the Clang importer brought in, as `CGPoint`.
        /// Every image using it has a descriptor of its own for the one type.
        var isImportedFromC = false

        /// The mangled name of the type it is declared in, by its body or an
        /// extension, when the image declares that type as well.
        var enclosingTypeName: String? = nil
    }

    /// What the table holds, in an object that never changes. A graph's queries
    /// hand tables around by the hundred thousand, and copying two dozen
    /// collections each time took a third of a walk over the ancestors.
    private let contents: Contents

    /// The path the host knows the image by, which is the key a
    /// ``RelationshipGraph`` files the table under.
    public var imagePath: String { contents.imagePath }

    /// The runtime names of the `@objc` protocols the image declares in Swift.
    /// One the source renamed to something else than its Swift name is left
    /// out: nothing in the image says which Objective-C protocol it became.
    public var objcProtocolNames: [String] { contents.objcProtocolNames }

    /// The types and protocols the image declares and those its relationships
    /// name.
    var types: RelatedTypeCatalog { contents.types }

    // MARK: - Pairs

    /// The runtime name of the Swift class with this mangled name; `nil` when
    /// the image declares no such class or keeps no class object for it, as for
    /// a generic class and one with a generic or resilient superclass.
    public func objcClassName(ofSwiftClassNamed mangledName: String) -> String? {
        contents.objcClassNamesBySwiftClassName[mangledName]
    }

    /// The mangled name of the image's Swift class the Objective-C runtime
    /// knows as `runtimeName`, whether the source chose that name or not.
    public func swiftClassName(ofObjCClassNamed runtimeName: String) -> String? {
        contents.swiftClassNamesByObjCClassName[runtimeName]
    }

    /// The runtime name of the `@objc` protocol with this mangled name.
    public func objcProtocolName(ofSwiftProtocolNamed mangledName: String) -> String? {
        contents.objcProtocolNamesBySwiftProtocolName[mangledName]
    }

    /// The mangled name of the `@objc` protocol the image declares in Swift
    /// that the Objective-C runtime knows as `runtimeName`. `nil` for a copy
    /// the image holds of another module's protocol.
    public func swiftProtocolName(ofObjCProtocolNamed runtimeName: String) -> String? {
        contents.swiftProtocolNamesByObjCProtocolName[runtimeName]
    }

    // MARK: - Classes Without a Class Object

    // A generic class, and one with a generic or resilient superclass, is not
    // in the image's class list, and so has no Objective-C side to pair it
    // with. Its class data has a name for it all the same, which other metadata
    // and an Objective-C table told of the class know it by.

    /// The classes without a class object that go by `name` on the Objective-C
    /// side: the runtime name in the class data, or for a generic class, whose
    /// class data has none, the qualified name with its parameters
    /// (`SwiftUI.NSHostingView<A>`). Two private generic classes can share one.
    func classesWithoutClassObject(named name: String) -> [RelatedType] {
        contents.classesWithoutClassObjectByObjCSideName.types(under: name, in: contents.types)
    }

    /// Whether the class with this mangled name is one of them. What it derives
    /// from and adopts is in this table then; an Objective-C table told of the
    /// class has a record of it too, which can name its superclass by a Swift
    /// name.
    func isClassWithoutClassObject(named mangledName: String) -> Bool {
        contents.objcSideNamesByClassNameWithoutClassObject[mangledName] != nil
    }

    /// The Swift class `name` means on the Objective-C side, with a class
    /// object or without. The first where two classes share the name.
    func swiftClass(onObjCSideNamed name: String) -> RelatedType? {
        swiftClassName(ofObjCClassNamed: name).flatMap(declaredType(named:)) ?? classesWithoutClassObject(named: name).first
    }

    /// What the class with this mangled name goes by on the Objective-C side,
    /// with a class object or without; `nil` for a name that another class of
    /// the image shares.
    func objcSideName(ofSwiftClassNamed mangledName: String) -> String? {
        if let runtimeName = objcClassName(ofSwiftClassNamed: mangledName) {
            return runtimeName
        }
        guard let name = contents.objcSideNamesByClassNameWithoutClassObject[mangledName], classesWithoutClassObject(named: name).count == 1 else { return nil }
        return name
    }

    // MARK: - Relationships

    /// Every name the table has an answer about: runtime, mangled and, for a
    /// protocol, qualified ones.
    var recordedNames: Set<String> {
        var names = Set(contents.types.declaredNames)
        names.formUnion(contents.declaredProtocolsByQualifiedName.keys)
        names.formUnion(contents.referencedProtocolsByQualifiedName.names)
        names.formUnion(contents.subclassesBySwiftClassName.names)
        names.formUnion(contents.subclassesByObjCClassName.names)
        names.formUnion(contents.conformedProtocolsByTypeName.names)
        names.formUnion(contents.conformersByProtocolName.names)
        names.formUnion(contents.refiningProtocolsBySwiftProtocolName.names)
        names.formUnion(contents.refiningProtocolsByObjCProtocolName.names)
        names.formUnion(contents.adoptersByObjCProtocolName.names)
        names.formUnion(contents.swiftClassNamesByObjCClassName.keys)
        names.formUnion(contents.classesWithoutClassObjectByObjCSideName.names)
        names.formUnion(contents.swiftProtocolNamesByObjCProtocolName.keys)
        return names
    }

    // A type of another image, and any Objective-C one, comes without an image
    // path: which image declares it is for the graph to find.
    //
    // Types and protocols are asked about by mangled name, which tells two
    // private ones of one qualified name apart.

    /// The type or protocol the image declares under this mangled name.
    func declaredType(named mangledName: String) -> RelatedType? {
        contents.types.swiftType(named: mangledName).flatMap { $0.imagePath == nil ? nil : $0 }
    }

    /// What the image declares, each declaration followed by where its
    /// enclosing type is in the list; the types first, then the protocols,
    /// each kind in the order the image lists it.
    var declaredTypes: [(type: RelatedType, enclosingTypeIndex: Int?)] {
        contents.types.declaredTypes
    }

    /// Whether ``declaredType(named:)`` finds one.
    func declaresType(named mangledName: String) -> Bool {
        contents.types.declaresSwiftType(named: mangledName)
    }

    /// Whether the type with this mangled name is a C one, of which the image
    /// has a copy as others do.
    func isTypeImportedFromC(named mangledName: String) -> Bool {
        contents.types.isSwiftTypeImportedFromC(named: mangledName)
    }

    /// The type or protocol of another image that a relationship of this one
    /// names by this mangled name.
    func referencedType(named mangledName: String) -> RelatedType? {
        contents.types.swiftType(named: mangledName).flatMap { $0.imagePath == nil ? $0 : nil }
    }

    /// The Swift protocol the image declares under this qualified name; the
    /// last of them when the image has two private ones of one name.
    func declaredProtocol(withQualifiedName qualifiedName: String) -> RelatedType? {
        contents.declaredProtocolsByQualifiedName[qualifiedName].map(contents.types.type(at:))
    }

    /// The Swift protocols of this qualified name that a relationship of the
    /// image names by a mangled name the image does not declare.
    func referencedProtocols(withQualifiedName qualifiedName: String) -> [RelatedType] {
        contents.referencedProtocolsByQualifiedName.types(under: qualifiedName, in: contents.types)
    }

    /// The superclass of a class the image declares: the generic class itself
    /// when it is bound to arguments. `nil` for a root class, one whose
    /// superclass cannot be read, and one of another image.
    func superclass(ofClassNamed mangledName: String) -> RelatedType? {
        contents.superclassesByClassName[mangledName].map(contents.types.type(at:))
    }

    /// The image's direct subclasses of a Swift class. A subclass of a bound
    /// generic class is found under the bound name and under the class's own.
    func directSubclasses(ofSwiftClassNamed mangledName: String) -> [RelatedType] {
        contents.subclassesBySwiftClassName.types(under: mangledName, in: contents.types)
    }

    /// The image's direct Swift subclasses of an Objective-C class, those
    /// without a class object included.
    func directSubclasses(ofObjCClassNamed runtimeName: String) -> [RelatedType] {
        contents.subclassesByObjCClassName.types(under: runtimeName, in: contents.types)
    }

    /// The Swift protocols this image makes the type conform to, in record
    /// order. The type can be another image's; an Objective-C class goes by its
    /// runtime name.
    func conformedProtocols(ofTypeNamed name: String) -> [RelatedType] {
        contents.conformedProtocolsByTypeName.types(under: name, in: contents.types)
    }

    /// The types this image makes conform to a Swift protocol, in record
    /// order, another image's included.
    func conformers(toProtocolNamed mangledName: String) -> [RelatedType] {
        contents.conformersByProtocolName.types(under: mangledName, in: contents.types)
    }

    /// The Objective-C protocols a class of the image adopts itself, in the
    /// order of its class data. Only for a class without a class object: what
    /// another adopts is in the image's Objective-C table.
    func adoptedObjCProtocols(ofClassNamed mangledName: String) -> [RelatedType] {
        contents.adoptedObjCProtocolsByClassName.types(under: mangledName, in: contents.types)
    }

    /// The image's classes without a class object that adopt an Objective-C
    /// protocol themselves.
    func adopters(ofObjCProtocolNamed runtimeName: String) -> [RelatedType] {
        contents.adoptersByObjCProtocolName.types(under: runtimeName, in: contents.types)
    }

    /// The protocols a Swift protocol of the image refines, Objective-C ones
    /// included. Empty for an `@objc` protocol, whose refinements are in its
    /// Objective-C metadata.
    func refinedProtocols(ofProtocolNamed mangledName: String) -> [RelatedType] {
        contents.refinedProtocolsByProtocolName.types(under: mangledName, in: contents.types)
    }

    /// The image's Swift protocols refining a Swift protocol.
    func protocols(refiningSwiftProtocolNamed mangledName: String) -> [RelatedType] {
        contents.refiningProtocolsBySwiftProtocolName.types(under: mangledName, in: contents.types)
    }

    /// The image's Swift protocols refining an Objective-C protocol.
    func protocols(refiningObjCProtocolNamed runtimeName: String) -> [RelatedType] {
        contents.refiningProtocolsByObjCProtocolName.types(under: runtimeName, in: contents.types)
    }
}

// MARK: - Storage

extension SwiftRelationshipTable {
    private final class Contents: Sendable {
        let imagePath: String

        let objcProtocolNames: [String]

        /// What the relationships below refer to by position.
        let types: RelatedTypeCatalog

        let declaredProtocolsByQualifiedName: [String: RelatedTypeCatalog.Position]

        let referencedProtocolsByQualifiedName: RelatedTypeLists

        let superclassesByClassName: [String: RelatedTypeCatalog.Position]

        let subclassesBySwiftClassName: RelatedTypeLists

        let subclassesByObjCClassName: RelatedTypeLists

        let conformedProtocolsByTypeName: RelatedTypeLists

        let conformersByProtocolName: RelatedTypeLists

        let refinedProtocolsByProtocolName: RelatedTypeLists

        let refiningProtocolsBySwiftProtocolName: RelatedTypeLists

        let refiningProtocolsByObjCProtocolName: RelatedTypeLists

        let adoptedObjCProtocolsByClassName: RelatedTypeLists

        let adoptersByObjCProtocolName: RelatedTypeLists

        let classesWithoutClassObjectByObjCSideName: RelatedTypeLists

        let objcSideNamesByClassNameWithoutClassObject: [String: String]

        let objcClassNamesBySwiftClassName: [String: String]

        let swiftClassNamesByObjCClassName: [String: String]

        let objcProtocolNamesBySwiftProtocolName: [String: String]

        let swiftProtocolNamesByObjCProtocolName: [String: String]

        init(_ builder: Builder) {
            var types = RelatedTypeCatalog(
                imagePath: builder.imagePath,
                declaredEntries: builder.declaredEntriesByName.values,
                referencedEntries: builder.referencedEntriesByName.values,
                objcClassNames: builder.referencedObjCClassNames,
                objcProtocolNames: builder.referencedObjCProtocolNames
            )
            let referencedProtocols = builder.referencedEntriesByName.values.map(\.type).filter { $0.kind == .swiftProtocol }
            imagePath = builder.imagePath
            objcProtocolNames = Array(builder.objcProtocolNamesBySwiftProtocolName.values)
            declaredProtocolsByQualifiedName = builder.declaredProtocolsByQualifiedName.mapValues { types.position(of: $0) }
            referencedProtocolsByQualifiedName = RelatedTypeLists(Dictionary(grouping: referencedProtocols, by: \.qualifiedName), positionedIn: &types)
            superclassesByClassName = builder.superclassesByClassName.mapValues { types.position(of: $0) }
            subclassesBySwiftClassName = RelatedTypeLists(builder.subclassesBySwiftClassName, positionedIn: &types)
            subclassesByObjCClassName = RelatedTypeLists(builder.subclassesByObjCClassName, positionedIn: &types)
            conformedProtocolsByTypeName = RelatedTypeLists(builder.conformedProtocolsByTypeName, positionedIn: &types)
            conformersByProtocolName = RelatedTypeLists(builder.conformersByProtocolName, positionedIn: &types)
            refinedProtocolsByProtocolName = RelatedTypeLists(builder.refinedProtocolsByProtocolName, positionedIn: &types)
            refiningProtocolsBySwiftProtocolName = RelatedTypeLists(builder.refiningProtocolsBySwiftProtocolName, positionedIn: &types)
            refiningProtocolsByObjCProtocolName = RelatedTypeLists(builder.refiningProtocolsByObjCProtocolName, positionedIn: &types)
            adoptedObjCProtocolsByClassName = RelatedTypeLists(builder.adoptedObjCProtocolsByClassName, positionedIn: &types)
            adoptersByObjCProtocolName = RelatedTypeLists(builder.adoptersByObjCProtocolName, positionedIn: &types)
            let classesWithoutClassObject = builder.objcSideNamesByClassNameWithoutClassObject.keys.compactMap { builder.declaredEntriesByName[$0]?.type }
            classesWithoutClassObjectByObjCSideName = RelatedTypeLists(
                Dictionary(grouping: classesWithoutClassObject) { builder.objcSideNamesByClassNameWithoutClassObject[$0.name] ?? $0.name },
                positionedIn: &types
            )
            self.types = types
            objcSideNamesByClassNameWithoutClassObject = Dictionary(builder.objcSideNamesByClassNameWithoutClassObject.map { ($0.key, $0.value) }) { first, _ in first }
            objcClassNamesBySwiftClassName = Dictionary(builder.objcClassNamesBySwiftClassName.map { ($0.key, $0.value) }) { first, _ in first }
            swiftClassNamesByObjCClassName = Dictionary(builder.objcClassNamesBySwiftClassName.map { ($0.value, $0.key) }) { first, _ in first }
            objcProtocolNamesBySwiftProtocolName = Dictionary(builder.objcProtocolNamesBySwiftProtocolName.map { ($0.key, $0.value) }) { first, _ in first }
            swiftProtocolNamesByObjCProtocolName = Dictionary(builder.objcProtocolNamesBySwiftProtocolName.map { ($0.value, $0.key) }) { first, _ in first }
        }
    }
}

// MARK: - Building

extension SwiftRelationshipTable {
    /// Reads a prepared indexer's own image; its sub-indexers have tables of
    /// their own. `imagePath` is the path the host knows the image by, which
    /// is the key a graph files the table under.
    ///
    /// Throws `CancellationError` when the task is cancelled, and nothing
    /// else: what cannot be read is left out.
    @_spi(Support)
    public init<MachO: MachOSwiftSectionRepresentableWithCache>(indexer: SwiftDeclarationIndexer<MachO>, imagePath: String) async throws {
        // Naming every type of an image demangles, prints and mangles by the
        // thousand; on the large-stack executor none of it changes threads.
        self = try await LargeStackTaskExecution.run {
            var builder = Builder(imagePath: imagePath)
            try builder.recordRelationships(of: indexer)
            return builder.makeTable()
        }
    }

    /// Declared here because it makes the private contents; the extension that
    /// reads an indexer is in a file of its own.
    @Loggable(.internal, subsystem: "com.machoswiftsection.type-relationships", category: "SwiftRelationshipTable")
    struct Builder {
        let imagePath: String

        /// The types and protocols the image declares by ``RelatedType/name``,
        /// types first, each kind in the order the indexer lists it.
        var declaredEntriesByName: OrderedDictionary<String, Entry> = [:]

        /// The Swift types and protocols of other images that a relationship of
        /// this one names, by ``RelatedType/name``.
        var referencedEntriesByName: OrderedDictionary<String, Entry> = [:]

        /// The runtime names of the Objective-C classes and protocols a Swift
        /// relationship of this image names.
        var referencedObjCClassNames: Set<String> = []

        var referencedObjCProtocolNames: Set<String> = []

        var declaredProtocolsByQualifiedName: [String: RelatedType] = [:]

        var superclassesByClassName: [String: RelatedType] = [:]

        var subclassesBySwiftClassName: [String: OrderedSet<RelatedType>] = [:]

        var subclassesByObjCClassName: [String: OrderedSet<RelatedType>] = [:]

        var conformedProtocolsByTypeName: [String: OrderedSet<RelatedType>] = [:]

        var conformersByProtocolName: [String: OrderedSet<RelatedType>] = [:]

        var refinedProtocolsByProtocolName: [String: OrderedSet<RelatedType>] = [:]

        var refiningProtocolsBySwiftProtocolName: [String: OrderedSet<RelatedType>] = [:]

        var refiningProtocolsByObjCProtocolName: [String: OrderedSet<RelatedType>] = [:]

        /// Those a class without a class object adopts, by its mangled name.
        var adoptedObjCProtocolsByClassName: [String: OrderedSet<RelatedType>] = [:]

        var adoptersByObjCProtocolName: [String: OrderedSet<RelatedType>] = [:]

        /// Mangled name → name on the Objective-C side, in the order declared.
        var objcSideNamesByClassNameWithoutClassObject: OrderedDictionary<String, String> = [:]

        /// Swift mangled name → runtime name, in the order declared.
        var objcClassNamesBySwiftClassName: OrderedDictionary<String, String> = [:]

        var objcProtocolNamesBySwiftProtocolName: OrderedDictionary<String, String> = [:]

        init(imagePath: String) {
            self.imagePath = imagePath
        }

        func makeTable() -> SwiftRelationshipTable {
            SwiftRelationshipTable(contents: Contents(self))
        }
    }
}
