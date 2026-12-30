import Foundation
import ObjCIndexing
import Testing
@_spi(Support) @testable import TypeRelationships

/// `RelationshipGraph` as a store of tables and a directory of names: which
/// images it holds, which types a name names, and which of a type's forms
/// stands for it.
@Suite
struct RelationshipGraphTests {
    typealias Reader = TypeRelationshipsFixture.Reader
    typealias Image = TypeRelationshipsFixture.Image

    private let observingRuntimeName = "_TtP16RelationshipBase9Observing_"

    // MARK: - Images

    @Test("the images are listed once each, whatever order their tables come in")
    func imagePathsAreSorted() async throws {
        let baseTables = try await TypeRelationshipsFixture.tables(of: .base, readBy: .file)
        let dependentTables = try await TypeRelationshipsFixture.tables(of: .dependent, readBy: .file)
        var graph = RelationshipGraph()
        #expect(graph.imagePaths.isEmpty)

        graph.insert(dependentTables.swiftTable)
        graph.insert(baseTables.objcTable)
        graph.insert(dependentTables.objcTable)

        #expect(graph.imagePaths == [Image.base.path, Image.dependent.path])
    }

    @Test("a table takes the place of the image's earlier one in the same language only")
    func insertingReplacesTheTable() async throws {
        var graph = try await TypeRelationshipsFixture.graph(of: [.base], readBy: .file)
        try #require(!graph.types(named: "RelationshipBase.Value").isEmpty)

        // The other image's Swift table, under the base's path.
        graph.insert(try await TypeRelationshipsFixture.swiftTable(of: TypeRelationshipsFixture.machOFile(of: .dependent), imagePath: Image.base.path))

        #expect(graph.imagePaths == [Image.base.path])
        #expect(graph.types(named: "RelationshipBase.Value").allSatisfy { $0.imagePath == nil })
        #expect(graph.types(named: "RelationshipDependent.Leaf").map(\.imagePath) == [Image.base.path])
        // The base's Objective-C table is still there.
        #expect(graph.types(named: "RBPanel") == [.objcClass("RBPanel", in: .base)])
    }

    @Test("removing one language leaves the other, and removing both the image")
    func removingOneLanguageLeavesTheOther() async throws {
        let graph = try await TypeRelationshipsFixture.graph(of: [.base], readBy: .file)

        var withoutSwift = graph
        withoutSwift.removeSwiftTable(forImagePath: Image.base.path)
        #expect(withoutSwift.imagePaths == [Image.base.path])
        #expect(withoutSwift.types(named: "RBPanel") == [.objcClass("RBPanel", in: .base)])
        #expect(withoutSwift.types(named: "RelationshipBase.Value").isEmpty)

        var withoutObjC = graph
        withoutObjC.removeObjCTable(forImagePath: Image.base.path)
        #expect(withoutObjC.imagePaths == [Image.base.path])
        #expect(withoutObjC.types(named: "RelationshipBase.Value") == [.base(.swiftStruct, "Value")])
        // Without the Objective-C table, an @objc protocol has its Swift side.
        #expect(withoutObjC.types(named: "RelationshipBase.Observing") == [.base(.swiftProtocol, "Observing")])

        withoutObjC.removeSwiftTable(forImagePath: Image.base.path)
        withoutObjC.removeSwiftTable(forImagePath: "/Fixture/NeverInserted")
        #expect(withoutObjC.imagePaths.isEmpty)
        // A value: the graph the copies were made of has everything.
        #expect(graph.types(named: "RelationshipBase.Value") == [.base(.swiftStruct, "Value")])
    }

    /// A query asks the images a name leads to, so a name left behind costs
    /// time and one missing loses answers.
    @Test("the names of a table leave with it, and those of the image's other table stay")
    func namesFollowTheTables() async throws {
        let tables = try await TypeRelationshipsFixture.tables(of: .base, readBy: .file)
        var graph = RelationshipGraph()
        graph.insert(tables.objcTable)
        graph.insert(tables.swiftTable)
        // Filed anew, a table is not there twice.
        graph.insert(tables.swiftTable)
        #expect(graph.nameIndex.imagePaths(recordingAnyOf: ["RBPanel"]) == [Image.base.path])

        graph.removeSwiftTable(forImagePath: Image.base.path)
        #expect(graph.nameIndex.imagePaths(recordingAnyOf: ["RBPanel"]) == [Image.base.path])
        #expect(graph.nameIndex.imagePaths(recordingAnyOf: [RelatedType.base(.swiftStruct, "Value").name]).isEmpty)

        graph.insert(tables.swiftTable)
        graph.removeObjCTable(forImagePath: Image.base.path)
        #expect(graph.nameIndex.imagePaths(recordingAnyOf: ["RBPanel"]) == [Image.base.path])

        graph.removeSwiftTable(forImagePath: Image.base.path)
        #expect(graph.nameIndex.isEmpty)
    }

    // MARK: - Names

    @Test("a runtime or mangled name finds the type it belongs to", arguments: Reader.allCases)
    func typesByRuntimeOrMangledName(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)
        let leaf = RelatedType.dependent(.swiftClass, "Leaf")

        #expect(graph.types(named: leaf.name) == [leaf])
        for prefix in ["$s", "_$s", "$S", "_$S"] {
            #expect(graph.types(named: prefix + leaf.name) == [leaf], "\(prefix)")
        }
        #expect(graph.types(named: "_TtC21RelationshipDependent4Leaf") == [leaf])
        #expect(graph.types(named: "RDButton") == [.dependent(.swiftClass, "RenamedButton")])
        #expect(graph.types(named: observingRuntimeName) == [.objcProtocol(observingRuntimeName, in: .base)])
        #expect(graph.types(named: "NoSuchType").isEmpty)
        #expect(graph.types(named: "").isEmpty)
    }

    /// What a file is bound to for another image's class, by the compiler that
    /// wrote the file.
    @Test("the symbol of a class leads to its mangled name, whichever compiler wrote it", arguments: [
        ("_$s5Other4BaseCN", "5Other4BaseC"),
        ("_$s5Other4BaseCMs", "5Other4BaseC"),
        ("_$S5Other4BaseCN", "5Other4BaseC"),
        ("__T05Other4BaseCN", "5Other4BaseC"),
        ("__TMC5Other4Base", "5Other4BaseC"),
        // Spelled in another way since.
        ("__TMC7Drawing11DrawingView", "7Drawing0A4ViewC"),
        ("__T0s10DictionaryV5OtherE4BaseCN", "SD5OtherE4BaseC"),
        ("_TtC5Other4Base", nil),
        ("__T05Other5PointVN", nil),
        ("__TMV5Other5Point", nil),
    ] as [(String, String?)])
    func classSymbols(symbol: String, mangledName: String?) {
        #expect(RelationshipGraph.mangledName(ofClassSymbol: symbol) == mangledName)
    }

    @Test("every symbol a class is looked for by leads back to it")
    func symbolsOfOneClass() {
        let symbols = RelationshipGraph.classSymbols(ofClassNamed: "5Other4BaseC")
        #expect(symbols.contains("__T05Other4BaseCN"))
        #expect(symbols.allSatisfy { RelationshipGraph.mangledName(ofClassSymbol: $0) == "5Other4BaseC" })
    }

    @Test("a qualified name finds a Swift type, and an @objc protocol by its Objective-C side", arguments: Reader.allCases)
    func typesByQualifiedName(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)

        #expect(graph.types(named: "RelationshipBase.Token") == [.base(.swiftStruct, "Token")])
        #expect(graph.types(named: "RelationshipBase.Observing") == [.objcProtocol(observingRuntimeName, in: .base)])
    }

    @Test("a name alone finds every type declared under it", arguments: Reader.allCases)
    func typesByOwnName(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)

        #expect(graph.types(named: "Token") == [.base(.swiftStruct, "Token"), .dependent(.swiftStruct, "Token")])
        // Declared in a method, whose signature its qualified name ends with.
        let visitors = graph.types(named: "Visitor")
        #expect(visitors.map(\.kind) == [.swiftStruct])
        #expect(visitors.map(\.imagePath) == [Image.dependent.path])
        #expect(graph.types(named: "Int").allSatisfy { !$0.qualifiedName.contains("Visitor") })
    }

    @Test("only the first way of reading a name that finds something counts")
    func earlierReadingsWin() async throws {
        var graph = try await TypeRelationshipsFixture.graph(readBy: .file)
        // `Leaf` names a Swift class by its last component …
        #expect(graph.types(named: "Leaf") == [.dependent(.swiftClass, "Leaf")])

        // … until an image has an Objective-C class of that name.
        graph.insert(try await TypeRelationshipsFixture.objcTable(declaringClassNamed: "Leaf", imagePath: "/Fixture/ObjC"))

        #expect(graph.types(named: "Leaf") == [RelatedType(kind: .objcClass, name: "Leaf", qualifiedName: "Leaf", imagePath: "/Fixture/ObjC")])
        #expect(graph.types(named: "RelationshipDependent.Leaf") == [.dependent(.swiftClass, "Leaf")])
    }

    @Test("a type no image declares is found by the relationships naming it", arguments: Reader.allCases)
    func undeclaredTypes(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(of: [.dependent], readBy: reader)
        let customStringConvertible = RelatedType(kind: .swiftProtocol, name: "s23CustomStringConvertibleP", qualifiedName: "Swift.CustomStringConvertible", imagePath: nil)

        // A superclass, the class of a conformance, that of a category.
        #expect(graph.types(named: "NSOperationQueue") == [.objcClass("NSOperationQueue")])
        #expect(graph.types(named: "NSDate") == [.objcClass("NSDate")])
        #expect(graph.types(named: "NSData") == [.objcClass("NSData")])
        // Swift ones, by each of their names.
        for name in ["s23CustomStringConvertibleP", "Swift.CustomStringConvertible", "CustomStringConvertible"] {
            #expect(graph.types(named: name) == [customStringConvertible])
        }
        #expect(graph.types(named: "RelationshipBase.Root") == [.undeclaredBase(.swiftClass, "Root")])

        // Declared once the base is there, and then never listed as unknown.
        let wholeGraph = try await TypeRelationshipsFixture.graph(readBy: reader)
        #expect(wholeGraph.types(named: "RelationshipBase.Root") == [.base(.swiftClass, "Root")])
    }

    /// `NSObject` is a protocol every image carries a copy of, and a class
    /// neither image declares.
    @Test("a declared protocol does not hide the undeclared class of its name", arguments: Reader.allCases)
    func classAndProtocolOfOneName(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)

        #expect(graph.types(named: "NSObject") == [.objcClass("NSObject"), .objcProtocol("NSObject", in: .base)])
    }

    /// A class object leads to its superclass only in memory: a standalone
    /// file names the nearest one and no further.
    @Test("a superclass past the one an image names is found as well")
    func distantSuperclass() async throws {
        let graph = try await TypeRelationshipsFixture.graph(of: [.dependent], readBy: .loadedImage)

        #expect(graph.types(named: "NSAttributedString") == [.objcClass("NSAttributedString")])
    }

    // MARK: - Representatives

    @Test("a protocol's copy is the preferred images', else the first by path", arguments: [Image.allCases, Image.allCases.reversed()])
    func objcProtocolRepresentative(insertionOrder: [Image]) async throws {
        let graph = try await TypeRelationshipsFixture.graph(of: insertionOrder, readBy: .file)

        for copy: RelatedType in [.objcProtocol("NSObject", in: .base), .objcProtocol("NSObject", in: .dependent), .objcProtocol("NSObject")] {
            #expect(graph.representative(of: copy) == .objcProtocol("NSObject", in: .base))
            #expect(graph.representative(of: copy, preferring: [Image.dependent.path]) == .objcProtocol("NSObject", in: .dependent))
            #expect(graph.representative(of: copy, preferring: ["/Fixture/NotCarryingIt"]) == .objcProtocol("NSObject", in: .base))
        }
    }

    @Test("a class is represented by its Swift side, an @objc protocol by its Objective-C one", arguments: Reader.allCases)
    func representativeSide(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)

        #expect(graph.representative(of: .objcClass("RDButton", in: .dependent)) == .dependent(.swiftClass, "RenamedButton"))
        #expect(graph.representative(of: .base(.swiftProtocol, "Observing")) == .objcProtocol(observingRuntimeName, in: .base))
        #expect(graph.representative(of: .base(.swiftProtocol, "Readable")) == .base(.swiftProtocol, "Readable"))
        // A reference without an image finds the declaration.
        #expect(graph.representative(of: .objcClass("RBPanel")) == .base(.swiftClass, "RenamedPanel"))
        #expect(graph.representative(of: .undeclaredBase(.swiftStruct, "Value")) == .base(.swiftStruct, "Value"))
        // What no image declares stands for itself.
        #expect(graph.representative(of: .objcClass("NSOperationQueue")) == .objcClass("NSOperationQueue"))
    }

    // MARK: - Counterparts

    @Test("the counterpart's counterpart is the type itself", arguments: Reader.allCases)
    func counterpartsLeadBack(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)

        for (swiftType, objcType): (RelatedType, RelatedType) in [
            (.dependent(.swiftClass, "RenamedButton"), .objcClass("RDButton", in: .dependent)),
            (.dependent(.swiftClass, "SidePanel"), .objcClass("_TtC21RelationshipDependent9SidePanel", in: .dependent)),
            (.base(.swiftClass, "RenamedPanel"), .objcClass("RBPanel", in: .base)),
            (.base(.swiftProtocol, "Observing"), .objcProtocol(observingRuntimeName, in: .base)),
            (.base(.swiftProtocol, "RBDelegating"), .objcProtocol("RBDelegating", in: .base)),
        ] {
            #expect(graph.counterpart(of: swiftType) == objcType)
            #expect(graph.counterpart(of: objcType) == swiftType)
        }
    }

    @Test("a copy of an @objc protocol leads to the declaring image", arguments: Reader.allCases)
    func counterpartOfAProtocolCopy(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)

        #expect(graph.counterpart(of: .objcProtocol(observingRuntimeName, in: .dependent)) == .base(.swiftProtocol, "Observing"))
    }

    /// Two images can each have a class the runtime would know by one name.
    @Test("an Objective-C class is not paired with another image's class of its name")
    func counterpartStaysInTheImage() async throws {
        var graph = try await TypeRelationshipsFixture.graph(readBy: .file)
        let objcButton = RelatedType(kind: .objcClass, name: "RDButton", qualifiedName: "RDButton", imagePath: "/Fixture/ObjC")
        graph.insert(try await TypeRelationshipsFixture.objcTable(declaringClassNamed: "RDButton", imagePath: "/Fixture/ObjC"))

        #expect(graph.counterpart(of: objcButton) == nil)
        #expect(graph.representative(of: objcButton) == objcButton)
        #expect(graph.counterpart(of: .objcClass("RDButton", in: .dependent)) == .dependent(.swiftClass, "RenamedButton"))
        #expect(graph.types(named: "RDButton") == [objcButton, .dependent(.swiftClass, "RenamedButton")])
    }

    @Test("a type with one side has no counterpart", arguments: Reader.allCases)
    func typesWithoutACounterpart(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader)

        for type: RelatedType in [
            .dependent(.swiftClass, "GenericView"),
            .dependent(.swiftClass, "IntegerBox"),
            .dependent(.swiftStruct, "Token"),
            .dependent(.swiftEnum, "Choice"),
            .base(.swiftProtocol, "Readable"),
            .objcProtocol("NSObject", in: .base),
            .objcClass("NSOperationQueue"),
        ] {
            #expect(graph.counterpart(of: type) == nil, "\(type.qualifiedName)")
        }
    }

    // MARK: - Encoding

    @Test("a tree of types decodes to what was encoded")
    func nodesRoundTripThroughJSON() throws {
        let node = RelationshipNode(
            type: .dependent(.swiftClass, "Leaf"),
            children: [RelationshipNode(type: .undeclaredBase(.swiftClass, "Root")), RelationshipNode(type: .objcProtocol("NSObject", in: .base))]
        )

        #expect(try JSONDecoder().decode(RelationshipNode.self, from: JSONEncoder().encode(node)) == node)
    }
}
