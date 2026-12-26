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

    /// Found through the class object of the superclass or not at all: a
    /// generic class has none of its own.
    @Test("the subclasses of an Objective-C class are those with a class object", arguments: Reader.allCases)
    func directSubclassesOfTheObjCSide(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)

        #expect(graph.directSubclasses(of: .objcClass(plainView, in: .base)) == [
            .base(.swiftClass, "RenamedPanel"),
            .dependent(.swiftClass, "RenamedButton"),
        ])
    }

    @Test("a generic class lists the classes deriving from it bound to arguments", arguments: Reader.allCases)
    func subclassesOfAGenericClass(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)

        #expect(graph.directSubclasses(of: .base(.swiftClass, "Box")) == [.dependent(.swiftClass, "IntegerBox")])
        #expect(try graph.superclassChain(of: .dependent(.swiftClass, "IntegerBox")) == [.base(.swiftClass, "Box")])
    }

    // MARK: - Conformers

    @Test("a Swift protocol lists the conformers that their own image makes conform", arguments: Reader.allCases)
    func conformersOfASwiftProtocol(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)
        let conformers = graph.conformers(to: .dependent(.swiftProtocol, "Marking"))

        // `Value` and `NSDate` conform as well, by an extension in an image
        // that does not declare them.
        #expect(conformers.prefix(3) == [.dependent(.swiftEnum, "Choice"), .dependent(.swiftClass, "SidePanel"), .dependent(.swiftStruct, "Token")])
        // Declared in a function, whose name its own goes on with.
        #expect(conformers.dropFirst(3).map(\.kind) == [.swiftStruct])
        #expect(conformers.last?.qualifiedName.contains("Visitor") == true)
    }

    @Test("an @objc protocol has its adopters on its Objective-C side", arguments: Reader.allCases)
    func conformersOfAnObjCProtocol(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)

        // `NSData` adopts it as well, through a category in an image that does
        // not declare the class.
        #expect(graph.conformers(to: .objcProtocol(observing, in: .base)) == [.dependent(.swiftClass, "SidePanel")])
        #expect(graph.conformers(to: .base(.swiftProtocol, "Observing")).isEmpty)
        #expect(graph.conformers(to: graph.representative(of: .base(.swiftProtocol, "Observing"))) == [.dependent(.swiftClass, "SidePanel")])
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
        #expect(graph.conformers(to: .objcProtocol(observing, in: .base)).isEmpty)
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

        #expect(Set(nodes.map(\.type)) == [.base(.swiftProtocol, "Writable"), readable])
        #expect(nodes.first { $0.type != readable }?.children == [RelationshipNode(type: readable)])
    }

    @Test("the ancestors of a type are the ones its own image records", arguments: Reader.allCases)
    func conformancesOfAnotherImage(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)

        // The dependent image makes it conform to `Marking`.
        #expect(try !graph.ancestors(of: .base(.swiftStruct, "Value")).contains { $0.type.qualifiedName.hasSuffix("Marking") })
        #expect(try graph.ancestors(of: .dependent(.swiftEnum, "Choice")).contains { $0.type == .dependent(.swiftProtocol, "Marking") })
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

    @Test("an @objc protocol's refined protocols are on its Objective-C side, where its ancestors start", arguments: Reader.allCases)
    func refinedProtocolsOfAnObjCProtocol(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)
        let swiftSide = RelatedType.base(.swiftProtocol, "Observing")

        #expect(try graph.refinedProtocols(of: swiftSide).isEmpty)
        #expect(try graph.refinedProtocols(of: .objcProtocol(observing, in: .base)) == [RelationshipNode(type: .objcProtocol("NSObject", in: .base))])
        #expect(try graph.ancestors(of: swiftSide) == [RelationshipNode(type: .objcProtocol("NSObject", in: .base))])
    }

    /// RuntimeViewer files a protocol under its qualified name, and so does
    /// everything recorded about one here.
    @Test("two private protocols of one qualified name are one, the last declared standing for both")
    func protocolsOfOneQualifiedName() async throws {
        let table = try await TypeRelationshipsFixture.swiftTableOfHomonymousProtocols()
        let types = table.declaredEntriesByName.values.map(\.type)
        let homonyms = types.filter { $0.kind == .swiftProtocol }
        let conformer = try #require(types.first { $0.kind == .swiftClass })
        try #require(Set(homonyms.map(\.name)).count == 2 && Set(homonyms.map(\.qualifiedName)).count == 1)
        try #require(Set(table.conformedProtocols(ofTypeNamed: conformer.name)) == Set(homonyms))
        var graph = RelationshipGraph()
        graph.insert(table)

        #expect(try graph.ancestors(of: conformer).map(\.type) == [homonyms[1], homonyms[1]])
        for homonym in homonyms {
            #expect(graph.representative(of: homonym) == homonym)
            #expect(graph.conformers(to: homonym) == [conformer])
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
        #expect(graph.conformers(to: objcProtocol) == [.dependent(.swiftClass, "SidePanel")])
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
        let swiftTypes = graph.tablesByImagePath.values.flatMap { $0.swiftTable?.declaredEntriesByName.values.map(\.type) ?? [] }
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
            for kind in [RelatedType.Kind.swiftClass, .swiftProtocol] {
                let handmadeType = Self.type(kind, name)
                builder.declaredEntriesByName[handmadeType.name] = SwiftRelationshipTable.Entry(type: handmadeType, ownName: name)
            }
            builder.declaredProtocolsByQualifiedName["Handmade.\(name)"] = Self.type(.swiftProtocol, name)
        }
        for (name, nextName) in zip(names, names.dropFirst()) {
            builder.superclassesByClassName[Self.type(.swiftClass, name).name] = Self.type(.swiftClass, nextName)
            builder.subclassesBySwiftClassName[Self.type(.swiftClass, nextName).name, default: []].append(Self.type(.swiftClass, name))
            builder.refinedProtocolsByProtocolQualifiedName["Handmade.\(name)", default: []].append(Self.type(.swiftProtocol, nextName))
            builder.refiningProtocolsBySwiftProtocolQualifiedName["Handmade.\(nextName)", default: []].append(Self.type(.swiftProtocol, name))
        }
        return builder.makeTable()
    }
}
