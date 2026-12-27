import Testing
@testable import TypeRelationships

/// `RelatedTypeCatalog` and the lists that refer to it: what goes in comes out
/// the same, whichever list of the catalog holds it.
@Suite
struct RelatedTypeCatalogTests {
    private static let declaredClass = RelatedType(kind: .swiftClass, name: "class", qualifiedName: "Module.Outer.Class", imagePath: "/Image")
    private static let declaredProtocol = RelatedType(kind: .swiftProtocol, name: "protocol", qualifiedName: "Module.Protocol", imagePath: "/Image")
    private static let referencedStruct = RelatedType(kind: .swiftStruct, name: "struct", qualifiedName: "Other.Value", imagePath: nil)
    private static let objcClass = RelatedType.objcClass(named: "NSObject", imagePath: nil)
    private static let objcProtocol = RelatedType.objcProtocol(named: "NSObject", imagePath: nil)

    private static func catalog() -> RelatedTypeCatalog {
        RelatedTypeCatalog(
            imagePath: "/Image",
            declaredEntries: [
                SwiftRelationshipTable.Entry(type: declaredClass, ownName: "Class"),
                SwiftRelationshipTable.Entry(type: declaredProtocol, ownName: "Protocol"),
            ],
            referencedEntries: [SwiftRelationshipTable.Entry(type: referencedStruct, ownName: "Value")],
            objcClassNames: ["NSObject"],
            objcProtocolNames: ["NSObject"]
        )
    }

    @Test("a type comes back as it went in, a class and a protocol of one runtime name apart")
    func typesByPosition() {
        var catalog = Self.catalog()
        for type in [Self.declaredClass, Self.declaredProtocol, Self.referencedStruct, Self.objcClass, Self.objcProtocol] {
            let position = catalog.position(of: type)
            #expect(catalog.type(at: position) == type)
        }
        #expect(Array(catalog.declaredNames) == ["class", "protocol"])
        #expect(Array(catalog.objcClassNames) == ["NSObject"])
        #expect(Array(catalog.objcProtocolNames) == ["NSObject"])
    }

    @Test("a type the catalog does not have is added as another image's")
    func addedTypes() {
        var catalog = Self.catalog()
        let addedType = RelatedType(kind: .swiftEnum, name: "enum", qualifiedName: "Other.Choice", imagePath: nil)
        let position = catalog.position(of: addedType)
        let objcPosition = catalog.position(of: .objcClass(named: "NSView", imagePath: nil))

        #expect(catalog.type(at: position) == addedType)
        #expect(catalog.swiftType(named: "enum") == addedType)
        #expect(catalog.type(at: objcPosition) == .objcClass(named: "NSView", imagePath: nil))
        #expect(Array(catalog.declaredNames) == ["class", "protocol"])
    }

    @Test("a list keeps its types in order, under its name only")
    func lists() {
        var catalog = Self.catalog()
        let lists = RelatedTypeLists(["first": [Self.objcProtocol, Self.declaredClass, Self.referencedStruct], "second": [Self.objcClass], "third": []], positionedIn: &catalog)

        #expect(Set(lists.names) == ["first", "second", "third"])
        #expect(lists.types(under: "first", in: catalog) == [Self.objcProtocol, Self.declaredClass, Self.referencedStruct])
        #expect(lists.types(under: "second", in: catalog) == [Self.objcClass])
        #expect(lists.types(under: "third", in: catalog).isEmpty)
        #expect(lists.types(under: "fourth", in: catalog).isEmpty)
    }

    @Test("a type is found by its own name, wherever its qualified name has it", arguments: [
        ("Module.Outer.Inner", "Inner"),
        ("Value", "Value"),
        // Declared in a function: the qualified name ends with the signature.
        ("Visitor #1 in Module.visit(_: Swift.Int) -> Swift.Int", "Visitor"),
        ("Module.Größe", "Größe"),
        ("Module.Outer", "Module.Outer"),
    ])
    func ownNames(qualifiedName: String, ownName: String) {
        let type = RelatedType(kind: .swiftStruct, name: "mangled", qualifiedName: qualifiedName, imagePath: "/Image")
        let catalog = RelatedTypeCatalog(imagePath: "/Image", declaredEntries: [SwiftRelationshipTable.Entry(type: type, ownName: ownName)], referencedEntries: [], objcClassNames: [], objcProtocolNames: [])

        #expect(catalog.swiftTypes(withOwnName: ownName) == [type])
        #expect(catalog.swiftTypes(withQualifiedName: qualifiedName) == [type])
        #expect(catalog.swiftTypes(withOwnName: "Int").isEmpty)
        #expect(catalog.swiftTypes(withOwnName: String(ownName.dropLast())).isEmpty)
    }
    @Test("the types of one own name come in the catalog's order, one declared in a function among them")
    func typesOfOneOwnName() {
        let qualifiedNames = ["Module.Visitor", "Visitor #1 in Module.visit(_: Swift.Int) -> Swift.Int", "Module.Outer.Visitor"]
        let types = qualifiedNames.map { RelatedType(kind: .swiftStruct, name: "mangled \($0)", qualifiedName: $0, imagePath: "/Image") }
        let catalog = RelatedTypeCatalog(
            imagePath: "/Image",
            declaredEntries: types.map { SwiftRelationshipTable.Entry(type: $0, ownName: "Visitor") },
            referencedEntries: [],
            objcClassNames: [],
            objcProtocolNames: []
        )

        #expect(catalog.swiftTypes(withOwnName: "Visitor") == types)
    }
}
