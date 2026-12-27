import Foundation
import ObjCIndexing
import OrderedCollections
import Testing
@_spi(Support) @testable import TypeRelationships

/// What a `RelationshipGraph` answers about a type: its lists, its chain of
/// superclasses, its trees, and a tree cut down to some images.
@Suite
struct RelationshipQueryTests {
    typealias Reader = TypeRelationshipsFixture.Reader
    typealias Image = TypeRelationshipsFixture.Image

    private let observing = "_TtP16RelationshipBase9Observing_"
    private let plainView = "_TtC16RelationshipBase9PlainView"
    private let sidePanel = "_TtC21RelationshipDependent9SidePanel"

    // MARK: - Direct Subclasses

    @Test("a class lists its direct subclasses in every image", arguments: Reader.allCases)
    func directSubclasses(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)

        #expect(graph.directSubclasses(of: .objcClass("NSObject")) == [.base(.swiftClass, "PlainView")])
        #expect(graph.directSubclasses(of: .base(.swiftClass, "PlainView")) == [
            .base(.swiftClass, "RenamedPanel"),
            .dependent(.swiftClass, "GenericView"),
            .dependent(.swiftClass, "RenamedButton"),
        ])
        #expect(graph.directSubclasses(of: .dependent(.swiftClass, "SidePanel")).isEmpty)
    }

    /// `GenericView` has no class object; Swift metadata alone tells of it.
    @Test("a class has the same subclasses on either side", arguments: Reader.allCases)
    func directSubclassesOfTheObjCSide(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)
        let subclasses = graph.directSubclasses(of: .objcClass(plainView, in: .base))

        #expect(subclasses == [
            .base(.swiftClass, "RenamedPanel"),
            .dependent(.swiftClass, "GenericView"),
            .dependent(.swiftClass, "RenamedButton"),
        ])
        #expect(graph.directSubclasses(of: .base(.swiftClass, "PlainView")) == subclasses)
    }

    /// Both tables have `PlainFormatter`, the Swift one alone the generic class.
    @Test("a generic Swift class is a subclass of its Objective-C superclass, and one in both tables is listed once", arguments: Reader.allCases)
    func genericSubclassOfAnObjCClass(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)
        let formatters: [RelatedType] = [.dependent(.swiftClass, "GenericFormatter"), .dependent(.swiftClass, "PlainFormatter")]

        #expect(graph.directSubclasses(of: .objcClass("NSFormatter")) == formatters)
        #expect(try graph.descendants(of: .objcClass("NSFormatter")).map(\.type) == formatters)
    }

    @Test("a generic class lists the classes deriving from it bound to arguments", arguments: Reader.allCases)
    func subclassesOfAGenericClass(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)

        #expect(graph.directSubclasses(of: .base(.swiftClass, "Box")) == [.dependent(.swiftClass, "IntegerBox")])
        #expect(try graph.superclassChain(of: .dependent(.swiftClass, "IntegerBox")) == [.base(.swiftClass, "Box")])
    }

    // MARK: - Conformers

    @Test("a Swift protocol lists its conformers in every image, whichever image makes them conform", arguments: Reader.allCases)
    func conformersOfASwiftProtocol(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)
        let conformers = graph.conformers(to: .dependent(.swiftProtocol, "Marking"))

        // `NSDate` and `Value` conform by an extension in an image that does
        // not declare them, and no image of the graph declares `NSDate`.
        #expect(conformers.prefix(5) == [
            .objcClass("NSDate"),
            .base(.swiftStruct, "Value"),
            .dependent(.swiftEnum, "Choice"),
            .dependent(.swiftClass, "SidePanel"),
            .dependent(.swiftStruct, "Token"),
        ])
        // Declared in a function, whose name its own goes on with.
        #expect(conformers.dropFirst(5).map(\.kind) == [.swiftStruct])
        #expect(conformers.last?.qualifiedName.contains("Visitor") == true)
    }

    @Test("an @objc protocol has the same adopters on either side", arguments: Reader.allCases)
    func conformersOfAnObjCProtocol(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)
        // The first adopts it by a category in another image than its own.
        let adopters: [RelatedType] = [.objcClass("NSData"), .dependent(.swiftClass, "SidePanel")]

        #expect(graph.conformers(to: .objcProtocol(observing, in: .base)) == adopters)
        #expect(graph.conformers(to: .objcProtocol(observing, in: .dependent)) == adopters)
        #expect(graph.conformers(to: .base(.swiftProtocol, "Observing")) == adopters)
    }

    @Test("a class adopts what a category of another image adds, once that image is in the graph", arguments: Reader.allCases)
    func categoryOnAnotherImagesClass(reader: Reader) async throws {
        let document = RelatedType(kind: .objcClass, name: "RODocument", qualifiedName: "RODocument", imagePath: "/Fixture/RelationshipObjCDeclaring")
        for images: [TypeRelationshipsFixture.CategoryImage] in [[.declaring, .extending], [.extending, .declaring]] {
            let graph = try await TypeRelationshipsFixture.graph(ofCategoryImages: images, readBy: reader)

            #expect(graph.conformers(to: .objcProtocol("ROSharing")) == [document])
            // The class adopts it itself, and a category of each image as well.
            #expect(graph.conformers(to: .objcProtocol("ROArchiving")) == [document])
            // Its own first, then its image's category, then the other image.
            #expect(try graph.ancestors(of: document).map(\.type.name) == ["ROArchiving", "ROExporting", "ROSharing", "NSObject"])
        }

        let declaringGraph = try await TypeRelationshipsFixture.graph(ofCategoryImages: [.declaring], readBy: reader)
        #expect(try declaringGraph.ancestors(of: document).map(\.type.name) == ["ROArchiving", "ROExporting", "NSObject"])

        // Without the image declaring it, the class is a name.
        let extendingGraph = try await TypeRelationshipsFixture.graph(ofCategoryImages: [.extending], readBy: reader)
        #expect(extendingGraph.conformers(to: .objcProtocol("ROSharing")) == [.objcClass("RODocument")])
        #expect(try extendingGraph.ancestors(of: .objcClass("RODocument")).map(\.type.name) == ["ROSharing", "ROArchiving"])
    }

    /// Read as files: the runtime would take one class for the other.
    @Test("what an image adds to a class of its own is not added to another image's class of the name")
    func categoryOnAHomonymousClass() async throws {
        let graph = try await TypeRelationshipsFixture.graph(ofCategoryImages: [.declaring, .homonymous], readBy: .file)
        func document(in image: TypeRelationshipsFixture.CategoryImage) -> RelatedType {
            RelatedType(kind: .objcClass, name: "RODocument", qualifiedName: "RODocument", imagePath: image.path)
        }

        #expect(try graph.ancestors(of: document(in: .declaring)).map(\.type.name) == ["ROArchiving", "ROExporting", "NSObject"])
        #expect(try graph.ancestors(of: document(in: .homonymous)).map(\.type.name) == ["ROUnrelated", "NSObject"])
        #expect(graph.conformers(to: .objcProtocol("ROUnrelated")) == [document(in: .homonymous)])
    }

    /// A standalone file names such a class by the symbol of its metadata, a
    /// loaded image by its runtime name.
    @Test("a category on another image's Swift class counts for the class", arguments: Reader.allCases, [Image.allCases, Image.allCases.reversed()])
    func categoryOnAnotherImagesSwiftClass(reader: Reader, insertionOrder: [Image]) async throws {
        let graph = try await TypeRelationshipsFixture.graph(of: insertionOrder, readBy: reader)
        let adopters: [RelatedType] = [.base(.swiftClass, "Cabinet"), .base(.swiftClass, "Drawer")]

        #expect(graph.conformers(to: .objcProtocol("RBDelegating", in: .base)) == adopters)
        #expect(graph.conformers(to: .base(.swiftProtocol, "RBDelegating")) == adopters)
        for adopter in adopters {
            #expect(try graph.ancestors(of: adopter).map(\.type) == [.objcProtocol("RBDelegating", in: .dependent)])
        }
    }

    /// `Drawer` is nowhere else in the dependent image: a symbol is all a
    /// standalone file has of it, and `OakCabinet`'s superclass names `Cabinet`.
    @Test("a Swift class whose image is not in the graph is listed by a name, never by a symbol")
    func categoryOnAnUndeclaredSwiftClass() async throws {
        let fileGraph = try await TypeRelationshipsFixture.graph(of: [.dependent], readBy: .file)
        #expect(fileGraph.conformers(to: .objcProtocol("RBDelegating")) == [.undeclaredBase(.swiftClass, "Cabinet")])
        #expect(try fileGraph.ancestors(of: .undeclaredBase(.swiftClass, "Cabinet")).map(\.type) == [.objcProtocol("RBDelegating", in: .dependent)])

        let imageGraph = try await TypeRelationshipsFixture.graph(of: [.dependent], readBy: .loadedImage)
        #expect(imageGraph.conformers(to: .objcProtocol("RBDelegating")) == [
            .objcClass("_TtC16RelationshipBase6Drawer"),
            .objcClass("_TtC16RelationshipBase7Cabinet"),
        ])
    }

    /// The image declaring the class is there, and its Swift table is not.
    @Test("a category on a Swift class without its Swift side is left out")
    func categoryOnAClassWithoutItsSwiftSide() async throws {
        var graph = try await TypeRelationshipsFixture.graph(readBy: .loadedImage)
        graph.removeSwiftTable(forImagePath: Image.base.path)

        #expect(graph.conformers(to: .objcProtocol("RBDelegating")).isEmpty)
    }

    @Test("adopting a protocol is not adopting the ones it refines", arguments: Reader.allCases)
    func conformanceIsNotDerived(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)

        // `Observing` refines it, and `SidePanel` adopts `Observing`.
        #expect(graph.conformers(to: .objcProtocol("NSObject", in: .dependent)).isEmpty)
    }

    @Test("a list is empty for a type of the wrong kind")
    func listsOfOtherKinds() async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: .file)

        for type: RelatedType in [.base(.swiftStruct, "Value"), .dependent(.swiftEnum, "Choice"), .dependent(.swiftProtocol, "Marking"), .objcProtocol(observing, in: .base)] {
            #expect(graph.directSubclasses(of: type).isEmpty)
            #expect(try graph.superclassChain(of: type).isEmpty)
        }
        for type: RelatedType in [.base(.swiftStruct, "Value"), .base(.swiftClass, "PlainView"), .objcClass("NSObject")] {
            #expect(graph.conformers(to: type).isEmpty)
            #expect(try graph.refinedProtocols(of: type).isEmpty)
        }
        #expect(try graph.descendants(of: .base(.swiftStruct, "Value")).isEmpty)
    }

    /// Its Swift metadata then has the runtime name for the class, as for one
    /// written in Objective-C.
    @Test("a Swift class another module sees through an Objective-C header is the one class")
    func swiftClassKnownByItsRuntimeName() throws {
        let swiftClass = Self.type(.swiftClass, "Panel")
        var declaring = SwiftRelationshipTable.Builder(imagePath: "/Fixture/Handmade")
        declaring.declare([swiftClass])
        declaring.objcClassNamesBySwiftClassName[swiftClass.name] = "HMPanel"
        let marking = RelatedType(kind: .swiftProtocol, name: "marking", qualifiedName: "Referring.Marking", imagePath: "/Fixture/Referring")
        let subclass = RelatedType(kind: .swiftClass, name: "subclass", qualifiedName: "Referring.Subclass", imagePath: "/Fixture/Referring")
        var referring = SwiftRelationshipTable.Builder(imagePath: "/Fixture/Referring")
        referring.declare([marking, subclass])
        referring.conformedProtocolsByTypeName["HMPanel"] = [marking]
        referring.conformersByProtocolName[marking.name] = [.objcClass("HMPanel")]
        referring.superclassesByClassName[subclass.name] = .objcClass("HMPanel")
        referring.subclassesByObjCClassName["HMPanel"] = [subclass]
        var graph = RelationshipGraph()
        graph.insert(declaring.makeTable())
        graph.insert(referring.makeTable())

        #expect(graph.conformers(to: marking) == [swiftClass])
        #expect(try graph.ancestors(of: swiftClass).map(\.type) == [marking])
        #expect(graph.directSubclasses(of: swiftClass) == [subclass])
        #expect(try graph.superclassChain(of: subclass) == [swiftClass])
    }

    // MARK: - A Missing Swift Side

    /// A list without a row is a list; an ancestor chain without a level has
    /// lost everything above it too.
    @Test("a Swift class without its Swift side leaves a list and stays in a chain", arguments: Reader.allCases)
    func classesWithoutASwiftSide(reader: Reader) async throws {
        var graph = try await TypeRelationshipsFixture.graph(readBy: reader)
        for imagePath in graph.imagePaths {
            graph.removeSwiftTable(forImagePath: imagePath)
        }

        #expect(graph.directSubclasses(of: .objcClass("NSObject")).isEmpty)
        #expect(graph.directSubclasses(of: .objcClass(plainView, in: .base)).isEmpty)
        // `SidePanel` is left out; the category's class has no Swift side.
        #expect(graph.conformers(to: .objcProtocol(observing, in: .base)) == [.objcClass("NSData")])
        #expect(try graph.superclassChain(of: .objcClass("RBPanel", in: .base)) == [.objcClass(plainView, in: .base), .objcClass("NSObject")])
        #expect(try outline(graph.ancestors(of: .objcClass("RBPanel", in: .base))) == [
            "objcClass \(plainView) base",
            "  objcClass NSObject -",
        ])
    }

    // MARK: - Superclass Chain

    @Test("a chain goes on through every image and past an Objective-C superclass", arguments: Reader.allCases)
    func superclassChain(reader: Reader) async throws {
        var graph = try await TypeRelationshipsFixture.graph(readBy: reader)
        let sidePanelChain: [RelatedType] = [.base(.swiftClass, "RenamedPanel"), .base(.swiftClass, "PlainView")]

        #expect(try graph.superclassChain(of: .dependent(.swiftClass, "SidePanel")) == sidePanelChain + [.objcClass("NSObject")])
        #expect(try graph.superclassChain(of: .objcClass(sidePanel, in: .dependent)) == sidePanelChain + [.objcClass("NSObject")])
        #expect(try graph.superclassChain(of: .dependent(.swiftClass, "GenericView")) == [.base(.swiftClass, "PlainView"), .objcClass("NSObject")])
        #expect(try graph.superclassChain(of: .base(.swiftClass, "Root")).isEmpty)
        // Its class object names `Swift._SwiftObject`, which is no superclass
        // from the other side either.
        #expect(try graph.superclassChain(of: .objcClass("_TtC16RelationshipBase4Root", in: .base)).isEmpty)
        #expect(graph.directSubclasses(of: .objcClass("_TtCs12_SwiftObject")).isEmpty)
        #expect(try graph.descendants(of: .objcClass("_TtCs12_SwiftObject")).isEmpty)
        #expect(try graph.superclassChain(of: .objcClass("NSObject")).isEmpty)

        graph.insert(try await TypeRelationshipsFixture.objcTable(declaringRootClassNamed: "NSObject", imagePath: "/Fixture/Root"))
        let declaredRoot = RelatedType(kind: .objcClass, name: "NSObject", qualifiedName: "NSObject", imagePath: "/Fixture/Root")
        #expect(try graph.superclassChain(of: .dependent(.swiftClass, "SidePanel")) == sidePanelChain + [declaredRoot])
    }

    /// Only an image in memory has a class object that leads past the class it
    /// names; a standalone file ends there.
    @Test("the levels above an undeclared superclass come from the subclass's class object")
    func levelsAboveAnUndeclaredSuperclass() async throws {
        var graph = try await TypeRelationshipsFixture.graph(of: [.dependent], readBy: .loadedImage)
        let attributedText = RelatedType.dependent(.swiftClass, "AttributedText")

        #expect(try graph.superclassChain(of: attributedText) == [.objcClass("NSMutableAttributedString"), .objcClass("NSAttributedString"), .objcClass("NSObject")])
        #expect(try graph.superclassChain(of: .dependent(.swiftClass, "SidePanel")) == [
            .undeclaredBase(.swiftClass, "RenamedPanel"),
            .objcClass(plainView),
            .objcClass("NSObject"),
        ])
        // Its class object names `Swift._SwiftObject` above `Root`.
        #expect(try graph.superclassChain(of: .dependent(.swiftClass, "Leaf")) == [.undeclaredBase(.swiftClass, "Root")])
        // No class object of its own.
        #expect(try graph.superclassChain(of: .dependent(.swiftClass, "GenericView")) == [.undeclaredBase(.swiftClass, "PlainView")])
        // A tree ends at the undeclared superclass.
        #expect(try graph.ancestors(of: attributedText).map(\.type) == [.objcClass("NSMutableAttributedString")])

        // A level some image declares is that image's class from there.
        graph.insert(try await TypeRelationshipsFixture.objcTable(declaringRootClassNamed: "NSObject", imagePath: "/Fixture/Root"))
        #expect(try graph.superclassChain(of: attributedText).map(\.imagePath) == [nil, nil, "/Fixture/Root"])

        let fileGraph = try await TypeRelationshipsFixture.graph(of: [.dependent], readBy: .file)
        #expect(try fileGraph.superclassChain(of: attributedText) == [.objcClass("NSMutableAttributedString")])
    }

    /// `Panel` stands for a class whose Swift superclass reference cannot be
    /// read; its class object names the superclass all the same.
    @Test("a superclass only the class object tells of is one on either side")
    func superclassOfTheClassObject() async throws {
        let panel = Self.type(.swiftClass, "Panel")
        var builder = SwiftRelationshipTable.Builder(imagePath: "/Fixture/Handmade")
        builder.declare([panel])
        builder.objcClassNamesBySwiftClassName[panel.name] = "HMPanel"
        var graph = RelationshipGraph()
        graph.insert(builder.makeTable())
        graph.insert(try await TypeRelationshipsFixture.objcTable(declaringClassNamed: "HMPanel", imagePath: "/Fixture/Handmade"))

        for side in [panel, RelatedType(kind: .objcClass, name: "HMPanel", qualifiedName: "HMPanel", imagePath: "/Fixture/Handmade")] {
            #expect(try graph.superclassChain(of: side) == [.objcClass("NSObject")])
            #expect(try graph.ancestors(of: side) == [RelationshipNode(type: .objcClass("NSObject"))])
        }
        #expect(graph.directSubclasses(of: .objcClass("NSObject")) == [panel])
    }

    // MARK: - Ancestors

    @Test("a class's ancestors are its protocols, then its superclass with its own", arguments: Reader.allCases)
    func ancestorsOfAClass(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)
        let expectedOutline = [
            "swiftProtocol RelationshipDependent.Marking dependent",
            "  swiftProtocol RelationshipBase.Writable base",
            "    swiftProtocol RelationshipBase.Readable base",
            "swiftProtocol RelationshipBase.Writable base",
            "  swiftProtocol RelationshipBase.Readable base",
            "swiftProtocol RelationshipBase.Readable base",
            "objcProtocol \(observing) dependent",
            "  objcProtocol NSObject dependent",
            "swiftClass RelationshipBase.RenamedPanel base",
            "  swiftClass RelationshipBase.PlainView base",
            "    objcClass NSObject -",
        ]

        #expect(try outline(graph.ancestors(of: .dependent(.swiftClass, "SidePanel"))) == expectedOutline)
        // A class registered with the Objective-C runtime is one class.
        #expect(try outline(graph.ancestors(of: .objcClass(sidePanel, in: .dependent))) == expectedOutline)
    }

    @Test("a protocol reached along two paths stands on both", arguments: Reader.allCases)
    func protocolOnTwoPaths(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)
        let readable = RelatedType.base(.swiftProtocol, "Readable")
        let nodes = try graph.ancestors(of: .base(.swiftStruct, "Value"))

        let writableNode = RelationshipNode(type: .base(.swiftProtocol, "Writable"), children: [RelationshipNode(type: readable)])
        #expect(nodes.contains(writableNode))
        #expect(nodes.contains(RelationshipNode(type: readable)))
        #expect(nodes.contains(RelationshipNode(type: .dependent(.swiftProtocol, "Marking"), children: [writableNode])))
    }

    /// The dependent image makes each of them conform to `Marking`, and `Value`
    /// conforms to the protocols it refines in both images.
    @Test("what another image's extension adds comes after what the type's own image records", arguments: Reader.allCases)
    func conformancesOfAnotherImage(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)
        let marking = RelatedType.dependent(.swiftProtocol, "Marking")

        let protocols = try graph.ancestors(of: .base(.swiftStruct, "Value")).map(\.type)
        #expect(Set(protocols.dropLast()) == [.base(.swiftProtocol, "Writable"), .base(.swiftProtocol, "Readable")])
        #expect(protocols.count == 3)
        #expect(protocols.last == marking)
        // An Objective-C class has its Swift conformances as well.
        #expect(try graph.ancestors(of: .objcClass("NSDate")).contains { $0.type == marking })

        let baseGraph = try await TypeRelationshipsFixture.graph(of: [.base], readBy: reader)
        #expect(try baseGraph.ancestors(of: .base(.swiftStruct, "Value")).count == 2)
    }

    /// The other images follow by path, the declaring one does not take part in
    /// that order.
    @Test("a type's own image comes first, even when its path sorts last")
    func declaringImageComesFirst() async throws {
        var graph = try await TypeRelationshipsFixture.graph(of: [.dependent], readBy: .file)
        let baseFile = try TypeRelationshipsFixture.machOFile(of: .base)
        graph.insert(try await TypeRelationshipsFixture.swiftTable(of: baseFile, imagePath: "/Fixture/ZDeclaring"))

        let protocols = try graph.ancestors(of: .undeclaredBase(.swiftStruct, "Value")).map(\.type)
        #expect(protocols.map(\.imagePath) == ["/Fixture/ZDeclaring", "/Fixture/ZDeclaring", Image.dependent.path])
    }

    /// The two directions read different tables.
    @Test("a type is among a protocol's conformers exactly when the protocol is on the first level of its ancestors", arguments: Reader.allCases)
    func conformersAndAncestorsAgree(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)
        let declaredTypes = graph.tablesByImagePath.values.flatMap { $0.swiftTable?.declaredTypes ?? [] }
        let isProtocol = { (type: RelatedType) in type.kind == .swiftProtocol || type.kind == .objcProtocol }
        let types = declaredTypes.filter { !isProtocol($0) } + [.objcClass("NSDate"), .objcClass("NSData")]
        let protocols = Set(declaredTypes.filter(isProtocol).map { graph.representative(of: $0) })

        var conformanceCount = 0
        for type in types {
            let adopted = try Set(graph.ancestors(of: type).map(\.type).filter(isProtocol).map { graph.representative(of: $0) }).intersection(protocols)
            #expect(adopted == protocols.filter { graph.conformers(to: $0).contains(type) }, "\(type.qualifiedName)")
            conformanceCount += adopted.count
        }
        #expect(conformanceCount > 15)
    }

    // MARK: - Refined Protocols

    @Test("a protocol's refined protocols cross images and languages", arguments: Reader.allCases)
    func refinedProtocols(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)
        let watching = RelatedType.dependent(.swiftProtocol, "Watching")

        let nodes = try graph.refinedProtocols(of: watching)
        #expect(Set(outline(nodes)) == [
            "objcProtocol \(observing) dependent",
            "  objcProtocol NSObject dependent",
            "swiftProtocol RelationshipBase.Readable base",
        ])
        #expect(try graph.ancestors(of: watching) == nodes)
        #expect(try graph.refinedProtocols(of: .base(.swiftProtocol, "Readable")).isEmpty)
    }

    @Test("an @objc protocol refines the same protocols on either side", arguments: Reader.allCases)
    func refinedProtocolsOfAnObjCProtocol(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)
        let refinedProtocols = [RelationshipNode(type: .objcProtocol("NSObject", in: .base))]

        for side: RelatedType in [.base(.swiftProtocol, "Observing"), .objcProtocol(observing, in: .base)] {
            #expect(try graph.refinedProtocols(of: side) == refinedProtocols)
            #expect(try graph.ancestors(of: side) == refinedProtocols)
        }
    }

    // MARK: - Protocols of One Qualified Name

    /// A mangled name tells them apart by a digest of the module and the file,
    /// for the first one the MD5 of `RelationshipHomonymsFirst.swift`.
    @Test("two private protocols of one qualified name have relationships of their own")
    func protocolsOfOneQualifiedName() async throws {
        let table = try await TypeRelationshipsFixture.swiftTableOfHomonymousProtocols()
        let types = table.declaredTypes
        func type(_ declaredName: String) throws -> RelatedType {
            try #require(types.first { $0.qualifiedName == "RelationshipHomonyms.\(declaredName)" })
        }
        let homonyms = types.filter { $0.qualifiedName == "RelationshipHomonyms.Homonym" }
        try #require(homonyms.count == 2)
        let first = try #require(homonyms.first { $0.name.contains("2FA6BA93C513BD031C9B5F630CD4E454") })
        let second = try #require(homonyms.first { $0 != first })
        let conformer = try type("Conformer")
        var graph = RelationshipGraph()
        graph.insert(table)

        #expect(try Set(graph.ancestors(of: conformer).map(\.type)) == [first, second, type("OfFirst"), type("OfSecond")])
        #expect(try graph.conformers(to: first) == [conformer, type("FirstOnly")])
        #expect(graph.conformers(to: second) == [conformer])
        #expect(try graph.refinedProtocols(of: first).map(\.type) == [type("OfFirst")])
        #expect(try graph.refinedProtocols(of: second).map(\.type) == [type("OfSecond")])
        #expect(try graph.descendants(of: first).map(\.type) == [type("Refining")])
        #expect(try graph.descendants(of: second).isEmpty)
        for homonym in [first, second] {
            #expect(graph.representative(of: homonym) == homonym)
        }
    }

    @Test("a protocol refining another of its qualified name is no cycle")
    func protocolRefiningItsHomonym() throws {
        let (outer, inner) = (Self.homonym("outer"), Self.homonym("inner"))
        var builder = SwiftRelationshipTable.Builder(imagePath: "/Fixture/Handmade")
        builder.declare([outer, inner])
        builder.refinedProtocolsByProtocolName[outer.name] = [inner]
        builder.refiningProtocolsBySwiftProtocolName[inner.name] = [outer]
        var graph = RelationshipGraph()
        graph.insert(builder.makeTable())

        #expect(try graph.refinedProtocols(of: outer) == [RelationshipNode(type: inner)])
        #expect(try graph.descendants(of: inner) == [RelationshipNode(type: outer)])
    }

    /// An image can spell a protocol's mangled name in a way its declaring image
    /// does not. The qualified name then leads to one protocol, never to two.
    @Test("a mangled name no image declares is looked up by the qualified name, in both directions")
    func protocolFoundByQualifiedName() throws {
        let (first, last) = (Self.homonym("first"), Self.homonym("last"))
        var declaring = SwiftRelationshipTable.Builder(imagePath: "/Fixture/Handmade")
        declaring.declare([first, last])
        let reference = RelatedType(kind: .swiftProtocol, name: "another spelling", qualifiedName: first.qualifiedName, imagePath: nil)
        let conformer = RelatedType(kind: .swiftStruct, name: "conformer", qualifiedName: "Referring.Conformer", imagePath: "/Fixture/Referring")
        let refining = RelatedType(kind: .swiftProtocol, name: "refining", qualifiedName: "Referring.Refining", imagePath: "/Fixture/Referring")
        var referring = SwiftRelationshipTable.Builder(imagePath: "/Fixture/Referring")
        referring.declare([conformer, refining])
        referring.referencedEntriesByName[reference.name] = SwiftRelationshipTable.Entry(type: reference, ownName: "Homonym")
        referring.conformedProtocolsByTypeName[conformer.name] = [reference]
        referring.conformersByProtocolName[reference.name] = [conformer]
        referring.refinedProtocolsByProtocolName[refining.name] = [reference]
        referring.refiningProtocolsBySwiftProtocolName[reference.name] = [refining]
        var graph = RelationshipGraph()
        graph.insert(referring.makeTable())
        graph.insert(declaring.makeTable())

        #expect(try graph.ancestors(of: conformer).map(\.type) == [last])
        #expect(try graph.refinedProtocols(of: refining).map(\.type) == [last])
        for spelling in [last, reference] {
            #expect(graph.conformers(to: spelling) == [conformer])
            #expect(try graph.descendants(of: spelling).map(\.type) == [refining])
        }
        #expect(graph.conformers(to: first).isEmpty)
        #expect(try graph.descendants(of: first).isEmpty)
    }

    /// Each image makes the type conform to the protocol it declares itself, as
    /// two images built from one source do.
    @Test("two protocols of one mangled name are two, on one level and in both directions")
    func protocolsOfOneMangledName() throws {
        let conformer = RelatedType(kind: .swiftStruct, name: "conformer", qualifiedName: "Handmade.Conformer", imagePath: "/Fixture/First")
        func marking(in imagePath: String) -> RelatedType {
            RelatedType(kind: .swiftProtocol, name: "marking", qualifiedName: "Handmade.Marking", imagePath: imagePath)
        }
        var graph = RelationshipGraph()
        for imagePath in ["/Fixture/First", "/Fixture/Second"] {
            var builder = SwiftRelationshipTable.Builder(imagePath: imagePath)
            builder.declare([marking(in: imagePath)])
            if conformer.imagePath == imagePath {
                builder.declare([conformer])
            }
            builder.conformedProtocolsByTypeName[conformer.name] = [marking(in: imagePath)]
            builder.conformersByProtocolName["marking"] = [conformer]
            graph.insert(builder.makeTable())
        }

        #expect(try graph.ancestors(of: conformer).map(\.type) == [marking(in: "/Fixture/First"), marking(in: "/Fixture/Second")])
        for imagePath in ["/Fixture/First", "/Fixture/Second"] {
            #expect(graph.conformers(to: marking(in: imagePath)) == [conformer])
        }
    }

    // MARK: - Descendants

    @Test("a class's descendants are nested by level", arguments: Reader.allCases)
    func descendantsOfAClass(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)
        let expectedOutline = [
            "swiftClass RelationshipBase.RenamedPanel base",
            "  swiftClass RelationshipDependent.SidePanel dependent",
            "swiftClass RelationshipDependent.GenericView dependent",
            "swiftClass RelationshipDependent.RenamedButton dependent",
        ]

        #expect(try outline(graph.descendants(of: .base(.swiftClass, "PlainView"))) == expectedOutline)
        // Asked by its Objective-C side, the walk starts from the Swift one.
        #expect(try outline(graph.descendants(of: .objcClass(plainView, in: .base))) == expectedOutline)
        #expect(try outline(graph.descendants(of: .objcClass("NSObject"))) == ["swiftClass RelationshipBase.PlainView base"] + expectedOutline.map { "  " + $0 })
    }

    @Test("a protocol's descendants are the protocols refining it, a copied one once", arguments: Reader.allCases)
    func descendantsOfAProtocol(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)

        #expect(try outline(graph.descendants(of: .base(.swiftProtocol, "Readable"))) == [
            "swiftProtocol RelationshipBase.Writable base",
            "  swiftProtocol RelationshipDependent.Marking dependent",
            "swiftProtocol RelationshipDependent.Watching dependent",
        ])
        // Both images carry a copy of each Objective-C protocol; a node stands
        // for the copy of the image its parent stands for.
        for (image, imageName) in [(Image.base, "base"), (.dependent, "dependent")] {
            #expect(try outline(graph.descendants(of: .objcProtocol("NSObject", in: image))) == [
                "objcProtocol \(observing) \(imageName)",
                "  swiftProtocol RelationshipDependent.Watching dependent",
            ])
        }
        #expect(try outline(graph.descendants(of: .base(.swiftProtocol, "Observing"))) == ["swiftProtocol RelationshipDependent.Watching dependent"])
    }

    // MARK: - Types of Images Outside the Graph

    /// A host can hold a type of an image it has no tables of, and asks which
    /// of its own images' types come from it.
    @Test("a type no image declares is answered by name", arguments: Reader.allCases, ["/Fixture/NotInTheGraph", nil])
    func typesOutsideTheGraph(reader: Reader, imagePath: String?) async throws {
        let graph = try await TypeRelationshipsFixture.graph(of: [.dependent], readBy: reader)
        func outside(_ type: RelatedType) -> RelatedType {
            RelatedType(kind: type.kind, name: type.name, qualifiedName: type.qualifiedName, imagePath: imagePath)
        }
        let button = RelatedType.dependent(.swiftClass, "RenamedButton")

        let swiftClass = outside(.base(.swiftClass, "PlainView"))
        #expect(graph.directSubclasses(of: swiftClass) == [.dependent(.swiftClass, "GenericView"), button])
        #expect(try graph.descendants(of: swiftClass).map(\.type) == [.dependent(.swiftClass, "GenericView"), button])
        let objcClass = outside(.objcClass("NSOperationQueue"))
        #expect(graph.directSubclasses(of: objcClass) == [.dependent(.swiftClass, "Queue")])
        #expect(try graph.descendants(of: objcClass).map(\.type) == [.dependent(.swiftClass, "Queue")])

        let swiftProtocol = outside(.base(.swiftProtocol, "Writable"))
        #expect(graph.conformers(to: swiftProtocol).contains(.dependent(.swiftEnum, "Choice")))
        #expect(try graph.descendants(of: swiftProtocol).map(\.type) == [.dependent(.swiftProtocol, "Marking")])
        let objcProtocol = outside(.objcProtocol(observing))
        #expect(graph.conformers(to: objcProtocol) == [.objcClass("NSData"), .dependent(.swiftClass, "SidePanel")])
        #expect(try graph.descendants(of: objcProtocol).map(\.type) == [.dependent(.swiftProtocol, "Watching")])
    }

    // MARK: - Protocol Copies

    @Test("a protocol is the copy of the image that names it", arguments: Reader.allCases)
    func protocolCopies(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)

        for image in Image.allCases {
            #expect(try graph.ancestors(of: .objcProtocol(observing, in: image)) == [RelationshipNode(type: .objcProtocol("NSObject", in: image))])
        }
        // Without an image of its own, it starts from the declaring one.
        #expect(try graph.ancestors(of: .objcProtocol(observing)) == [RelationshipNode(type: .objcProtocol("NSObject", in: .base))])
    }

    @Test("which copy a protocol stands for: the naming image's, a preferred one, the first by path")
    func protocolCopyChoice() {
        let carrierImagePaths = ["/images/A", "/images/B", "/images/C"]
        func copy(among carrierImagePaths: [String], referencedFrom imagePath: String?, preferring imagePaths: Set<String>?) -> String? {
            RelationshipGraph.preferredCarrierImagePath(among: carrierImagePaths, referencedFrom: imagePath, preferring: imagePaths)
        }

        #expect(copy(among: carrierImagePaths, referencedFrom: "/images/C", preferring: nil) == "/images/C")
        #expect(copy(among: carrierImagePaths, referencedFrom: "/images/D", preferring: nil) == "/images/A")
        #expect(copy(among: carrierImagePaths, referencedFrom: nil, preferring: nil) == "/images/A")
        // The preferred images win over the one naming the protocol.
        #expect(copy(among: carrierImagePaths, referencedFrom: "/images/C", preferring: ["/images/B"]) == "/images/B")
        #expect(copy(among: carrierImagePaths, referencedFrom: "/images/C", preferring: ["/images/C", "/images/A"]) == "/images/C")
        #expect(copy(among: carrierImagePaths, referencedFrom: nil, preferring: ["/images/X"]) == "/images/A")
        #expect(copy(among: [], referencedFrom: "/images/C", preferring: nil) == nil)
    }

    /// An @objc protocol says which image it comes from, unlike one written in
    /// Objective-C.
    @Test("an @objc protocol is the declaring image's copy, whichever path sorts first")
    func declaringImageOwnsItsObjCProtocol() async throws {
        // The dependent image carries a copy, and sorts before this path.
        let declaringImagePath = "/Fixture/ZDeclaring"
        let baseFile = try TypeRelationshipsFixture.machOFile(of: .base)
        var graph = try await TypeRelationshipsFixture.graph(of: [.dependent], readBy: .file)
        graph.insert(try await TypeRelationshipsFixture.objcTable(of: baseFile, imagePath: declaringImagePath))
        graph.insert(try await TypeRelationshipsFixture.swiftTable(of: baseFile, imagePath: declaringImagePath))
        let declaringCopy = RelatedType(kind: .objcProtocol, name: observing, qualifiedName: observing, imagePath: declaringImagePath)
        let swiftSide = try #require(graph.counterpart(of: declaringCopy))

        #expect(graph.representative(of: swiftSide) == declaringCopy)
        #expect(graph.representative(of: .objcProtocol(observing, in: .dependent)) == declaringCopy)
        #expect(graph.representative(of: swiftSide, preferring: [Image.dependent.path]) == .objcProtocol(observing, in: .dependent))
        #expect(graph.types(named: observing) == [declaringCopy])
        #expect(try graph.ancestors(of: swiftSide).map(\.type.imagePath) == [declaringImagePath])
    }

    @Test("no answer depends on the order the images were added in", arguments: Reader.allCases)
    func answersDoNotFollowInsertionOrder(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(of: Image.allCases, readBy: reader)
        let reversedGraph = try await TypeRelationshipsFixture.graph(of: Image.allCases.reversed(), readBy: reader)
        let swiftTypes = graph.tablesByImagePath.values.flatMap { $0.swiftTable?.declaredTypes ?? [] }
        let types = swiftTypes + swiftTypes.compactMap { graph.counterpart(of: $0) } + [.objcClass("NSObject"), .objcProtocol("NSObject")]
        try #require(types.count > 20)

        for type in types {
            #expect(graph.representative(of: type) == reversedGraph.representative(of: type))
            #expect(graph.directSubclasses(of: type) == reversedGraph.directSubclasses(of: type))
            #expect(graph.conformers(to: type) == reversedGraph.conformers(to: type))
            #expect(try graph.superclassChain(of: type) == reversedGraph.superclassChain(of: type))
            #expect(try graph.ancestors(of: type) == reversedGraph.ancestors(of: type))
            #expect(try graph.refinedProtocols(of: type) == reversedGraph.refinedProtocols(of: type))
            #expect(try graph.descendants(of: type) == reversedGraph.descendants(of: type))
        }
    }

    // MARK: - Damaged Images

    @Test("a cycle ends where it closes")
    func cycles() throws {
        var graph = RelationshipGraph()
        graph.insert(Self.swiftTable(ofHierarchy: ["First", "Second", "First"]))
        let (firstClass, secondClass) = (Self.type(.swiftClass, "First"), Self.type(.swiftClass, "Second"))
        let (firstProtocol, secondProtocol) = (Self.type(.swiftProtocol, "First"), Self.type(.swiftProtocol, "Second"))

        #expect(try graph.superclassChain(of: firstClass) == [secondClass])
        #expect(try graph.ancestors(of: firstClass) == [RelationshipNode(type: secondClass)])
        #expect(try graph.descendants(of: firstClass) == [RelationshipNode(type: secondClass)])
        #expect(try graph.refinedProtocols(of: firstProtocol) == [RelationshipNode(type: secondProtocol)])
        #expect(try graph.descendants(of: firstProtocol) == [RelationshipNode(type: secondProtocol)])
    }

    @Test("a walk goes sixty-four levels deep and no further")
    func depthLimit() throws {
        let names = (0 ... 80).map { "Level\($0)" }
        var graph = RelationshipGraph()
        graph.insert(Self.swiftTable(ofHierarchy: names))

        #expect(try graph.superclassChain(of: Self.type(.swiftClass, "Level0")).map(\.name) == (1 ... 64).map { Self.type(.swiftClass, "Level\($0)").name })
        #expect(try Self.depth(of: graph.ancestors(of: Self.type(.swiftClass, "Level0"))) == 64)
        #expect(try Self.depth(of: graph.descendants(of: Self.type(.swiftClass, "Level80"))) == 64)
        #expect(try Self.depth(of: graph.refinedProtocols(of: Self.type(.swiftProtocol, "Level0"))) == 64)
        #expect(try Self.depth(of: graph.descendants(of: Self.type(.swiftProtocol, "Level80"))) == 64)
        // Short of the limit, everything is there.
        #expect(try graph.superclassChain(of: Self.type(.swiftClass, "Level30")).count == 50)
    }

    // MARK: - Cancellation

    @Test("a cancelled task gets no answer rather than part of one")
    func cancellation() async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: .file)
        let panel = RelatedType.dependent(.swiftClass, "SidePanel")
        let watching = RelatedType.dependent(.swiftProtocol, "Watching")
        let queries: [@Sendable () throws -> Void] = [
            { _ = try graph.superclassChain(of: panel) },
            { _ = try graph.ancestors(of: panel) },
            { _ = try graph.refinedProtocols(of: watching) },
            { _ = try graph.descendants(of: .objcClass("NSObject")) },
        ]

        for query in queries {
            try query()
            let cancelledQuery = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                try query()
            }
            await #expect(throws: CancellationError.self) { try await cancelledQuery.value }
        }
    }

    @Test("a walk stops at the level it is cancelled on")
    func cancellationDuringAWalk() async throws {
        let (first, second) = (Self.type(.swiftClass, "First"), Self.type(.swiftClass, "Second"))
        let walk = Task {
            let path = RelationshipWalkPath(startingAt: first)
            let nextPath = try path.descending(into: second)
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try nextPath?.descending(into: Self.type(.swiftClass, "Third"))
        }

        await #expect(throws: CancellationError.self) { try await walk.value }
    }

    // MARK: - Scope

    @Test("cut down to some images, a tree keeps their types and the nodes leading to them")
    func scopedNodes() {
        func node(_ name: String, in imagePath: String?, _ children: [RelationshipNode] = []) -> RelationshipNode {
            RelationshipNode(type: RelatedType(kind: .objcClass, name: name, qualifiedName: name, imagePath: imagePath), children: children)
        }
        let nodes = [
            node("PathToInside", in: "/images/Outside", [node("Inside", in: "/images/Inside")]),
            node("OutsideOnly", in: "/images/Outside", [node("AlsoOutside", in: "/images/Outside")]),
            node("InsideWithOutsideChild", in: "/images/Inside", [node("OutsideChild", in: "/images/Outside")]),
            node("UndeclaredToInside", in: nil, [node("InsideBelowUndeclared", in: "/images/Inside")]),
            node("UndeclaredOnly", in: nil),
        ]

        #expect(RelationshipGraph().nodes(nodes, leadingInto: ["/images/Inside"]) == [
            node("PathToInside", in: "/images/Outside", [node("Inside", in: "/images/Inside")]),
            node("InsideWithOutsideChild", in: "/images/Inside"),
            node("UndeclaredToInside", in: nil, [node("InsideBelowUndeclared", in: "/images/Inside")]),
        ])
    }

    @Test("cut down to some images, a protocol moves onto a copy inside them", arguments: Reader.allCases)
    func scopedProtocolCopies(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)
        let ancestors = try graph.ancestors(of: .dependent(.swiftClass, "SidePanel"))

        #expect(outline(graph.nodes(ancestors, leadingInto: [Image.base.path])) == [
            "swiftProtocol RelationshipDependent.Marking dependent",
            "  swiftProtocol RelationshipBase.Writable base",
            "    swiftProtocol RelationshipBase.Readable base",
            "swiftProtocol RelationshipBase.Writable base",
            "  swiftProtocol RelationshipBase.Readable base",
            "swiftProtocol RelationshipBase.Readable base",
            "objcProtocol \(observing) base",
            "  objcProtocol NSObject base",
            "swiftClass RelationshipBase.RenamedPanel base",
            "  swiftClass RelationshipBase.PlainView base",
        ])
        #expect(graph.nodes(ancestors, leadingInto: ["/Fixture/NotCarryingIt"]).isEmpty)
        // A copy of an image the graph has no tables of moves as well.
        let outsideCopy = RelatedType(kind: .objcProtocol, name: observing, qualifiedName: observing, imagePath: "/Fixture/NotInTheGraph")
        #expect(graph.nodes([RelationshipNode(type: outsideCopy)], leadingInto: [Image.dependent.path]) == [RelationshipNode(type: .objcProtocol(observing, in: .dependent))])
        #expect(graph.nodes(ancestors, leadingInto: Set(graph.imagePaths)).count == ancestors.count)
    }
}

// MARK: - Helpers

extension RelationshipQueryTests {
    /// One line per node, two spaces per level: the kind, the qualified name and
    /// the image, `-` for none.
    private func outline(_ nodes: [RelationshipNode], depth: Int = 0) -> [String] {
        nodes.flatMap { node in
            let imageName = switch node.type.imagePath {
            case Image.base.path: "base"
            case Image.dependent.path: "dependent"
            case let imagePath: imagePath ?? "-"
            }
            return [String(repeating: "  ", count: depth) + "\(node.type.kind.rawValue) \(node.type.qualifiedName) \(imageName)"] + outline(node.children, depth: depth + 1)
        }
    }

    private static func depth(of nodes: [RelationshipNode]) -> Int {
        nodes.map { 1 + depth(of: $0.children) }.max() ?? 0
    }

    private static func type(_ kind: RelatedType.Kind, _ name: String) -> RelatedType {
        RelatedType(kind: kind, name: "\(name)-\(kind.rawValue)", qualifiedName: "Handmade.\(name)", imagePath: "/Fixture/Handmade")
    }

    /// A table no compiler writes: classes each deriving from the next, and
    /// protocols each refining the next.
    private static func swiftTable(ofHierarchy names: [String]) -> SwiftRelationshipTable {
        var builder = SwiftRelationshipTable.Builder(imagePath: "/Fixture/Handmade")
        for name in names {
            builder.declare([type(.swiftClass, name), type(.swiftProtocol, name)])
        }
        for (name, nextName) in zip(names, names.dropFirst()) {
            builder.superclassesByClassName[Self.type(.swiftClass, name).name] = Self.type(.swiftClass, nextName)
            builder.subclassesBySwiftClassName[Self.type(.swiftClass, nextName).name, default: []].append(Self.type(.swiftClass, name))
            builder.refinedProtocolsByProtocolName[Self.type(.swiftProtocol, name).name, default: []].append(Self.type(.swiftProtocol, nextName))
            builder.refiningProtocolsBySwiftProtocolName[Self.type(.swiftProtocol, nextName).name, default: []].append(Self.type(.swiftProtocol, name))
        }
        return builder.makeTable()
    }

    /// One of several protocols of the qualified name `Handmade.Homonym`.
    private static func homonym(_ name: String) -> RelatedType {
        RelatedType(kind: .swiftProtocol, name: name, qualifiedName: "Handmade.Homonym", imagePath: "/Fixture/Handmade")
    }
}

extension SwiftRelationshipTable.Builder {
    /// Adds declarations as reading an image does: the last protocol of a
    /// qualified name is the one found by it.
    fileprivate mutating func declare(_ types: [RelatedType]) {
        for type in types {
            declaredEntriesByName[type.name] = SwiftRelationshipTable.Entry(type: type, ownName: type.qualifiedName.components(separatedBy: ".").last ?? type.qualifiedName)
            if type.kind == .swiftProtocol {
                declaredProtocolsByQualifiedName[type.qualifiedName] = type
            }
        }
    }
}
