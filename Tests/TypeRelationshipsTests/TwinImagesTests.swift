import ObjCIndexing
import OrderedCollections
import Testing
@_spi(Support) @testable import TypeRelationships

/// Two images that declare types of the same names, as the two copies of
/// SwiftUI in the shared cache do, and a third that refers to them. What an
/// image records about a name is about the type that name leads to from there.
@Suite
struct TwinImagesTests {
    typealias TwinImage = TypeRelationshipsFixture.TwinImage

    /// The referring image is compiled against the second twin and still counts
    /// for the first: a graph knows of no dependencies, and takes the first by
    /// path for an image that declares no such type itself.
    @Test("a class has the subclasses of its own image and of those referring to it")
    func directSubclasses() async throws {
        let graph = try await TypeRelationshipsFixture.graph(ofTwinImages: TwinImage.allCases)

        for className in ["Panel", "Root", "Box"] {
            #expect(graph.directSubclasses(of: TwinImage.first.type(.swiftClass, className)) == [
                TwinImage.referring.type(.swiftClass, "Guest\(className)"),
                TwinImage.first.type(.swiftClass, "First\(className)"),
            ])
            #expect(graph.directSubclasses(of: TwinImage.second.type(.swiftClass, className)) == [
                TwinImage.second.type(.swiftClass, "Second\(className)"),
            ])
        }
        // The same from the Objective-C side.
        #expect(graph.directSubclasses(of: TwinImage.second.objcClass("_TtC16RelationshipTwin5Panel")) == [TwinImage.second.type(.swiftClass, "SecondPanel")])
    }

    @Test("a Swift protocol has the conformers of its own image and of those referring to it")
    func conformers() async throws {
        let graph = try await TypeRelationshipsFixture.graph(ofTwinImages: TwinImage.allCases)

        #expect(graph.conformers(to: TwinImage.first.type(.swiftProtocol, "Marking")) == [
            TwinImage.referring.type(.swiftStruct, "GuestValue"),
            TwinImage.first.type(.swiftEnum, "Choice"),
            TwinImage.first.type(.swiftClass, "FirstPanel"),
            TwinImage.first.type(.swiftStruct, "FirstValue"),
            TwinImage.first.type(.swiftStruct, "Value"),
        ])
        #expect(graph.conformers(to: TwinImage.second.type(.swiftProtocol, "Marking")) == [
            TwinImage.second.type(.swiftEnum, "Choice"),
            TwinImage.second.type(.swiftClass, "SecondPanel"),
            TwinImage.second.type(.swiftStruct, "SecondValue"),
            TwinImage.second.type(.swiftStruct, "Value"),
        ])
    }

    @Test("a Swift protocol is refined by the protocols of its own image and of those referring to it")
    func descendants() async throws {
        let graph = try await TypeRelationshipsFixture.graph(ofTwinImages: TwinImage.allCases)

        #expect(try graph.descendants(of: TwinImage.first.type(.swiftProtocol, "Marking")) == [
            RelationshipNode(type: TwinImage.referring.type(.swiftProtocol, "GuestRefining")),
            RelationshipNode(type: TwinImage.first.type(.swiftProtocol, "Refining"), children: [
                RelationshipNode(type: TwinImage.first.type(.swiftProtocol, "FirstRefining")),
            ]),
        ])
        #expect(try graph.descendants(of: TwinImage.second.type(.swiftProtocol, "Marking")) == [
            RelationshipNode(type: TwinImage.second.type(.swiftProtocol, "Refining"), children: [
                RelationshipNode(type: TwinImage.second.type(.swiftProtocol, "SecondRefining")),
            ]),
        ])
    }

    @Test("what a third image adds goes to one of the types, of every kind")
    func ancestors() async throws {
        let graph = try await TypeRelationshipsFixture.graph(ofTwinImages: TwinImage.allCases)
        let adding = TwinImage.referring.type(.swiftProtocol, "Adding")

        for (kind, declaredName) in [(RelatedType.Kind.swiftClass, "Panel"), (.swiftClass, "Root"), (.swiftStruct, "Value"), (.swiftEnum, "Choice")] {
            #expect(try graph.ancestors(of: TwinImage.first.type(kind, declaredName)).contains { $0.type == adding }, "\(declaredName)")
            #expect(try !graph.ancestors(of: TwinImage.second.type(kind, declaredName)).contains { $0.type == adding }, "\(declaredName)")
        }
        #expect(graph.conformers(to: adding).allSatisfy { $0.imagePath == TwinImage.first.path })
    }

    /// The runtime has one protocol of a name, whoever registers it, and an
    /// image adopting one does not say whose it means.
    @Test("an @objc protocol both images declare is one, from every side of it")
    func objcProtocol() async throws {
        let graph = try await TypeRelationshipsFixture.graph(ofTwinImages: TwinImage.allCases)
        let copies = [TwinImage.first, .second].map { RelatedType.objcProtocol("_TtP16RelationshipTwin9Reporting_", inImageAt: $0.path) }
        let swiftSides = [TwinImage.first, .second].map { $0.type(.swiftProtocol, "Reporting") }
        let adopters = [TwinImage.first.type(.swiftClass, "FirstPanel"), TwinImage.second.type(.swiftClass, "SecondPanel")]

        for side in copies + swiftSides {
            #expect(graph.representative(of: side) == copies[0], "\(side)")
            #expect(graph.representative(of: side, preferring: [TwinImage.second.path]) == copies[1], "\(side)")
            #expect(graph.conformers(to: side) == adopters, "\(side)")
        }
        for name in [copies[0].name, "RelationshipTwin.Reporting", "Reporting"] {
            #expect(graph.types(named: name) == [copies[0]], "\(name)")
        }
    }

    private static func importedType(_ kind: RelatedType.Kind, name: String, qualifiedName: String, in image: TwinImage) -> RelatedType {
        RelatedType(kind: kind, name: name, qualifiedName: qualifiedName, imagePath: image.path)
    }

    /// There is one `CGPoint`, and what any image adds is added to it.
    @Test("a C type is one type, whichever image's descriptor stands for it")
    func importedType() async throws {
        let graph = try await TypeRelationshipsFixture.graph(ofTwinImages: TwinImage.allCases, showsImportedTypes: true)
        let points = [TwinImage.first, .second].map { Self.importedType(.swiftStruct, name: "So7CGPointV", qualifiedName: "__C.CGPoint", in: $0) }

        for point in points {
            #expect(graph.representative(of: point) == points[0])
            #expect(graph.representative(of: point, preferring: [TwinImage.second.path]) == points[1])
            let protocols = try Set(graph.ancestors(of: point).map(\.type))
            #expect(protocols.isSuperset(of: [TwinImage.first.type(.swiftProtocol, "FirstMeasuring"), TwinImage.second.type(.swiftProtocol, "SecondMeasuring")]))
        }
        for name in ["So7CGPointV", "__C.CGPoint", "CGPoint"] {
            #expect(graph.types(named: name) == [points[0]], "\(name)")
        }
        // Each protocol's image lists its own copy.
        #expect(graph.conformers(to: TwinImage.first.type(.swiftProtocol, "FirstMeasuring")) == [points[0]])
        #expect(graph.conformers(to: TwinImage.second.type(.swiftProtocol, "SecondMeasuring")) == [points[1]])

        // Both images record this one.
        let convertibles = graph.types(named: "Swift.CustomStringConvertible")
        try #require(convertibles.count == 1)
        #expect(graph.conformers(to: convertibles[0]).filter { $0.qualifiedName == "__C.CGSize" }.map(\.imagePath) == [TwinImage.first.path])

        let relationshipCount = try graph.expectDirectionsToAgree()
        #expect(relationshipCount > 30)
    }

    /// Both images have a descriptor of the two classes, and each says that one
    /// derives from the other.
    @Test("a list has a C class once, by the copy of the image asked about, and it counts for every image with one")
    func importedClasses() async throws {
        let graph = try await TypeRelationshipsFixture.graph(ofTwinImages: TwinImage.allCases, showsImportedTypes: true)
        let paths = [TwinImage.first, .second].map { Self.importedType(.swiftClass, name: "So9CGPathRefa", qualifiedName: "__C.CGPathRef", in: $0) }
        let mutablePaths = [TwinImage.first, .second].map { Self.importedType(.swiftClass, name: "So16CGMutablePathRefa", qualifiedName: "__C.CGMutablePathRef", in: $0) }

        for (path, mutablePath) in zip(paths, mutablePaths) {
            #expect(graph.directSubclasses(of: path) == [mutablePath])
            #expect(try graph.superclassChain(of: mutablePath) == [path])
        }
        let descendants = try graph.descendants(of: paths[0])
        #expect(graph.nodes(descendants, leadingInto: [TwinImage.second.path]).map(\.type) == [mutablePaths[1]])
        #expect(graph.nodes(descendants, leadingInto: [TwinImage.referring.path]).isEmpty)
    }

    @Test("two Objective-C classes of one name have subclasses and categories of their own")
    func objcClasses() async throws {
        let graph = try await TypeRelationshipsFixture.graph(ofObjCTwinImages: TwinImage.allCases)

        #expect(graph.directSubclasses(of: TwinImage.first.objcClass("RTDocument")) == [
            TwinImage.first.objcClass("RTFirstDocument"),
            TwinImage.referring.objcClass("RTReferringDocument"),
        ])
        #expect(graph.directSubclasses(of: TwinImage.second.objcClass("RTDocument")) == [TwinImage.second.objcClass("RTSecondDocument")])
        #expect(try graph.ancestors(of: TwinImage.first.objcClass("RTDocument")).map(\.type.name) == ["RTSharing", "NSObject"])
        #expect(try graph.ancestors(of: TwinImage.second.objcClass("RTDocument")).map(\.type.name) == ["NSObject"])
        try graph.expectDirectionsToAgree()
    }

    @Test("the two directions of every relationship agree")
    func directionsAgree() async throws {
        let graph = try await TypeRelationshipsFixture.graph(ofTwinImages: TwinImage.allCases)

        let relationshipCount = try graph.expectDirectionsToAgree()
        #expect(relationshipCount > 30)
    }

    /// There is nothing to tell them apart by then.
    @Test("a type neither image declares has the subclasses and conformers of both")
    func undeclaredTypes() async throws {
        let graph = try await TypeRelationshipsFixture.graph(ofTwinImages: TwinImage.allCases)

        for imagePath in ["/Fixture/NotInTheGraph", nil] {
            let rootClass = RelatedType(kind: .objcClass, name: "NSObject", qualifiedName: "NSObject", imagePath: imagePath)
            #expect(graph.directSubclasses(of: rootClass) == [TwinImage.first.type(.swiftClass, "Panel"), TwinImage.second.type(.swiftClass, "Panel")])
        }
    }
}

extension RelationshipGraph {
    /// The types and protocols the images of the graph declare, an Objective-C
    /// class or protocol by its representative.
    var declaredTypes: Set<RelatedType> {
        var types = Set(tablesByImagePath.values.flatMap { $0.swiftTable?.declaredTypes ?? [] }.map { representative(of: $0) })
        for (imagePath, tables) in tablesByImagePath {
            types.formUnion((tables.objcTable?.classNames ?? []).map { representative(of: .objcClass($0, inImageAt: imagePath)) })
            types.formUnion((tables.objcTable?.protocolNames ?? []).map { representative(of: .objcProtocol($0, inImageAt: imagePath)) })
        }
        return types
    }

    /// Checks every declared type: the first superclass of each direct subclass
    /// is the class, a class is among its superclass's subclasses, a protocol
    /// is on the first level of exactly its conformers, and it is refined by
    /// exactly the protocols that say so.
    ///
    /// - Returns: How many relationships there were to check.
    @discardableResult
    func expectDirectionsToAgree(sourceLocation: SourceLocation = #_sourceLocation) throws -> Int {
        let types = declaredTypes
        let isProtocol = { (type: RelatedType) in type.kind == .swiftProtocol || type.kind == .objcProtocol }
        let protocols = types.filter(isProtocol)
        var relationshipCount = 0

        for type in types {
            for subclass in directSubclasses(of: type) {
                #expect(try superclassChain(of: subclass).first.map { representative(of: $0) } == type, "\(subclass) below \(type)", sourceLocation: sourceLocation)
                relationshipCount += 1
            }
            if let superclass = try superclassChain(of: type).first {
                #expect(directSubclasses(of: superclass).contains { representative(of: $0) == type }, "\(type) below \(superclass)", sourceLocation: sourceLocation)
                relationshipCount += 1
            }
            let listedProtocols = try Set(ancestors(of: type).map(\.type).filter(isProtocol).map { representative(of: $0) }).intersection(protocols)
            let relatedProtocols = try isProtocol(type)
                ? protocols.filter { try descendants(of: $0).contains { representative(of: $0.type) == type } }
                : protocols.filter { conformers(to: $0).contains { representative(of: $0) == type } }
            #expect(listedProtocols == relatedProtocols, "\(type)", sourceLocation: sourceLocation)
            relationshipCount += listedProtocols.count
        }
        return relationshipCount
    }
}

extension RelatedType {
    static func objcClass(_ runtimeName: String, inImageAt imagePath: String) -> RelatedType {
        RelatedType(kind: .objcClass, name: runtimeName, qualifiedName: runtimeName, imagePath: imagePath)
    }

    static func objcProtocol(_ runtimeName: String, inImageAt imagePath: String) -> RelatedType {
        RelatedType(kind: .objcProtocol, name: runtimeName, qualifiedName: runtimeName, imagePath: imagePath)
    }
}
