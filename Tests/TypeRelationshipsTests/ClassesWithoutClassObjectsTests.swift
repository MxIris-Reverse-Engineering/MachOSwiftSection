import ObjCIndexing
import OrderedCollections
import Testing
@_spi(Support) @testable import TypeRelationships

/// The Swift classes an image keeps no class object for: generic ones and those
/// with a generic or a resilient ancestor. The Objective-C class list does not
/// have them, and a host may or may not tell its Objective-C index of them.
/// Every test holds for both.
@Suite
struct ClassesWithoutClassObjectsTests {
    typealias Reader = TypeRelationshipsFixture.Reader
    typealias ClassImage = TypeRelationshipsFixture.ClassImage

    private func client(_ declaredName: String) -> RelatedType {
        ClassImage.client.type(.swiftClass, declaredName)
    }

    /// Every class of the client without a class object but the two of one
    /// name, with what it goes by on the Objective-C side.
    private static let objcSideNames = [
        "GenericPanel": "RelationshipClient.GenericPanel<A>",
        "GenericRoot": "RelationshipClient.GenericRoot<A>",
        "WidePanel": "_TtC18RelationshipClient9WidePanel",
        "WideRoot": "_TtC18RelationshipClient8WideRoot",
        "OuterPanel": "_TtC18RelationshipClient10OuterPanel",
        "LowerPanel": "_TtC18RelationshipClient10LowerPanel",
        // The name `@objc(…)` gives it.
        "InnerPanel": "RCRenamedPanel",
    ]

    // MARK: - Adopted Protocols

    @Test("a class without a class object is among the adopters of an Objective-C protocol", arguments: Reader.allCases, [true, false])
    func conformers(reader: Reader, suppliesClasses: Bool) async throws {
        let graph = try await TypeRelationshipsFixture.graph(ofClassImages: [.kit, .client], readBy: reader, suppliesClasses: suppliesClasses)

        let expectedNames = [
            "RCDragging": ["GenericPanel", "GenericRoot", "Homonym", "OuterPanel", "Slider"],
            "RCDropping": ["Homonym", "InnerPanel", "LowerPanel", "WidePanel", "WideRoot"],
        ]
        for (protocolName, classNames) in expectedNames {
            for side: RelatedType in [.objcProtocol(protocolName, inImageAt: ClassImage.client.path), ClassImage.client.type(.swiftProtocol, protocolName)] {
                let conformers = graph.conformers(to: side)
                #expect(conformers.map(\.qualifiedName) == classNames.map { "RelationshipClient.\($0)" })
                #expect(conformers.allSatisfy { $0.kind == .swiftClass && $0.imagePath == ClassImage.client.path })
            }
        }
    }

    @Test("the Objective-C protocols of a class without a class object come after its Swift ones", arguments: Reader.allCases, [true, false])
    func ancestors(reader: Reader, suppliesClasses: Bool) async throws {
        let graph = try await TypeRelationshipsFixture.graph(ofClassImages: [.kit, .client], readBy: reader, suppliesClasses: suppliesClasses)

        let expectedNames = [
            "GenericPanel": ["RelationshipClient.Marking", "RCDragging", "NSObject"],
            "WidePanel": ["RCDropping", "RelationshipClient.GenericPanel"],
            "OuterPanel": ["RelationshipClient.Marking", "RCDragging", "RelationshipKit.ResilientBase"],
            "LowerPanel": ["RCDropping", "RelationshipClient.OuterPanel"],
            "GenericRoot": ["RCDragging"],
            "WideRoot": ["RCDropping", "RelationshipClient.GenericRoot"],
        ]
        for (className, ancestorNames) in expectedNames {
            #expect(try graph.ancestors(of: client(className)).map(\.type.qualifiedName) == ancestorNames, "\(className)")
        }
        // The superclass has its own underneath.
        #expect(try graph.ancestors(of: client("WidePanel")).last?.children.map(\.type.qualifiedName) == expectedNames["GenericPanel"])
    }

    /// Both are `RelationshipClient.Homonym<A>` on the Objective-C side.
    @Test("two private generic classes of one name adopt a protocol each", arguments: Reader.allCases, [true, false])
    func classesOfOneName(reader: Reader, suppliesClasses: Bool) async throws {
        let graph = try await TypeRelationshipsFixture.graph(ofClassImages: [.kit, .client], readBy: reader, suppliesClasses: suppliesClasses)
        let dragging = try #require(graph.conformers(to: .objcProtocol("RCDragging")).first { $0.qualifiedName == "RelationshipClient.Homonym" })
        let dropping = try #require(graph.conformers(to: .objcProtocol("RCDropping")).first { $0.qualifiedName == "RelationshipClient.Homonym" })

        #expect(dragging != dropping)
        #expect(try graph.ancestors(of: dragging).map(\.type.name) == ["RCDragging", "NSObject"])
        #expect(try graph.ancestors(of: dropping).map(\.type.name) == ["RCDropping", "NSObject"])
        #expect(Set(graph.types(named: "RelationshipClient.Homonym<A>")) == [dragging, dropping])
        // The name does not tell which is meant; it is one of them all the same.
        #expect([dragging, dropping].contains(graph.representative(of: .objcClass("RelationshipClient.Homonym<A>"))))
    }

    @Test("which of two classes of one name the Objective-C table keeps makes no difference", arguments: [false, true])
    func suppliedClassesOfOneName(reversesSuppliedClasses: Bool) async throws {
        let graph = try await TypeRelationshipsFixture.graph(ofClassImages: [.kit, .client], readBy: .file, suppliesClasses: true, reversesSuppliedClasses: reversesSuppliedClasses)

        for protocolName in ["RCDragging", "RCDropping"] {
            #expect(graph.conformers(to: .objcProtocol(protocolName)).count { $0.qualifiedName == "RelationshipClient.Homonym" } == 1, "\(protocolName)")
        }
    }

    /// The other tests would find an image by what its Objective-C table has
    /// under the name.
    @Test("the Swift table alone answers for a class without a class object", arguments: Reader.allCases)
    func swiftTableAlone(reader: Reader) async throws {
        var graph = try await TypeRelationshipsFixture.graph(ofClassImages: [.client], readBy: reader, suppliesClasses: false)
        graph.removeObjCTable(forImagePath: ClassImage.client.path)

        #expect(graph.conformers(to: .objcProtocol("RCDropping")).map(\.qualifiedName) == ["Homonym", "InnerPanel", "LowerPanel", "WidePanel", "WideRoot"].map { "RelationshipClient.\($0)" })
        // The table has this name from the adoption and from nothing else.
        #expect(graph.conformers(to: .objcProtocol("NSCacheDelegate")) == [client("GenericOwner")])
        #expect(try graph.ancestors(of: client("GenericRoot")).map(\.type) == [.objcProtocol("RCDragging")])
        for (className, objcSideName) in Self.objcSideNames {
            #expect(graph.representative(of: .objcClass(objcSideName)) == client(className), "\(objcSideName)")
        }
    }

    /// In a file the category of a class with a resilient ancestor is bound to
    /// the class's stub, those of the others to their metadata. In memory the
    /// stub names nothing, and the category's own local symbol names the class.
    @Test("a category of another image counts for a class without a class object", arguments: Reader.allCases, [true, false])
    func categoriesOfAnotherImage(reader: Reader, suppliesClasses: Bool) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader, suppliesClasses: suppliesClasses)
        let adopters = ["InnerPanel", "OuterPanel", "Slider", "WidePanel", "WideRoot"].map(client)

        #expect(graph.conformers(to: .objcProtocol("RVSharing")) == adopters)
        for adopter in adopters {
            #expect(try graph.ancestors(of: adopter).contains { $0.type.name == "RVSharing" }, "\(adopter.qualifiedName)")
        }
    }

    /// A Swift 4.2 compiler begins the symbol of a class's metadata with `$S`.
    /// The stubs, which it does not have, keep their names here.
    @Test("a category bound to a class by the symbol Swift 4.2 gives it counts like any other", arguments: [true, false])
    func categoriesNamingClassesAsSwift4_2(suppliesClasses: Bool) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: .file, suppliesClasses: suppliesClasses, namesClassesAsSwift4_2: true)
        let adopters = ["InnerPanel", "OuterPanel", "Slider", "WidePanel", "WideRoot"].map(client)

        #expect(graph.conformers(to: .objcProtocol("RVSharing")) == adopters)
        for adopter in adopters {
            #expect(try graph.ancestors(of: adopter).contains { $0.type.name == "RVSharing" }, "\(adopter.qualifiedName)")
        }
    }

    /// The compiler makes a category of it, on the class's stub, and nothing
    /// but a local symbol of the category says whose stub that is.
    @Test("an extension in the image of a class with a resilient ancestor counts, stripped or not", arguments: [false, true], [true, false])
    func extensionsOfTheSameImage(isStripped: Bool, suppliesClasses: Bool) async throws {
        let graph = try await TypeRelationshipsFixture.graph(ofClassImages: [.kit, .client], readBy: .file, suppliesClasses: suppliesClasses, isStripped: isStripped)
        let extendedPanel = client("ExtendedPanel")

        #expect(graph.conformers(to: .objcProtocol("RCResizing")) == [extendedPanel])
        #expect(try graph.ancestors(of: extendedPanel).map(\.type.qualifiedName) == ["RCResizing", "RelationshipClient.LowerPanel"])
    }

    @Test("an extension in a loaded image of a class with a resilient ancestor counts", arguments: [true, false])
    func extensionsOfTheSameLoadedImage(suppliesClasses: Bool) async throws {
        let graph = try await TypeRelationshipsFixture.graph(ofClassImages: [.kit, .client], readBy: .loadedImage, suppliesClasses: suppliesClasses)

        #expect(graph.conformers(to: .objcProtocol("RCResizing")) == [client("ExtendedPanel")])
    }

    @Test("a category bound to the class stub of an undeclared class is left out, not listed by the symbol")
    func categoriesOnUndeclaredClasses() async throws {
        let graph = try await TypeRelationshipsFixture.graph(ofClassImages: [.guest], readBy: .file, suppliesClasses: false)

        #expect(graph.conformers(to: .objcProtocol("RVSharing")).isEmpty)
    }

    // MARK: - Names of the Objective-C Side

    @Test("a class without a class object is found by its name on the Objective-C side", arguments: Reader.allCases, [true, false])
    func namesOfTheObjCSide(reader: Reader, suppliesClasses: Bool) async throws {
        let graph = try await TypeRelationshipsFixture.graph(ofClassImages: [.kit, .client], readBy: reader, suppliesClasses: suppliesClasses)

        for (className, objcSideName) in Self.objcSideNames {
            #expect(graph.types(named: objcSideName) == [client(className)], "\(objcSideName)")
            for imagePath in [ClassImage.client.path, nil] {
                let objcSide = RelatedType(kind: .objcClass, name: objcSideName, qualifiedName: objcSideName, imagePath: imagePath)
                #expect(graph.representative(of: objcSide) == client(className), "\(objcSideName)")
                #expect(graph.directSubclasses(of: objcSide) == graph.directSubclasses(of: client(className)), "\(objcSideName)")
                #expect(try graph.superclassChain(of: objcSide) == graph.superclassChain(of: client(className)), "\(objcSideName)")
                #expect(try graph.ancestors(of: objcSide) == graph.ancestors(of: client(className)), "\(objcSideName)")
                #expect(try graph.descendants(of: objcSide) == graph.descendants(of: client(className)), "\(objcSideName)")
            }
        }
        #expect(graph.directSubclasses(of: client("GenericPanel")) == [client("WidePanel")])
        #expect(graph.directSubclasses(of: client("OuterPanel")) == [client("LowerPanel")])
        #expect(graph.directSubclasses(of: client("LowerPanel")) == [client("ExtendedPanel")])
        #expect(try graph.superclassChain(of: client("LowerPanel")) == [client("OuterPanel"), ClassImage.kit.type(.swiftClass, "ResilientBase"), .objcClass("NSObject")])
    }

    /// Hosts mark a class as an Objective-C one, and offer to go to that side
    /// of it, by these.
    @Test("a class without a class object has no Objective-C side", arguments: Reader.allCases, [true, false])
    func noCounterpart(reader: Reader, suppliesClasses: Bool) async throws {
        let graph = try await TypeRelationshipsFixture.graph(ofClassImages: [.kit, .client], readBy: reader, suppliesClasses: suppliesClasses)
        let table = try #require(graph.tablesByImagePath[ClassImage.client.path]?.swiftTable)

        for (className, objcSideName) in Self.objcSideNames {
            #expect(graph.counterpart(of: client(className)) == nil, "\(className)")
            #expect(graph.counterpart(of: .objcClass(objcSideName, inImageAt: ClassImage.client.path)) == nil, "\(objcSideName)")
            #expect(table.objcClassName(ofSwiftClassNamed: client(className).name) == nil, "\(className)")
            #expect(table.swiftClassName(ofObjCClassNamed: objcSideName) == nil, "\(objcSideName)")
        }
        #expect(graph.counterpart(of: client("Slider")) == .objcClass("_TtC18RelationshipClient6Slider", inImageAt: ClassImage.client.path))
    }

    /// An Objective-C table told of the classes calls the superclass of one by
    /// its Swift name when another image declares it, there being no other.
    @Test("a class of another image is found by every name it has", arguments: Reader.allCases, [true, false])
    func declaredSuperclass(reader: Reader, suppliesClasses: Bool) async throws {
        let graph = try await TypeRelationshipsFixture.graph(ofClassImages: [.kit, .client], readBy: reader, suppliesClasses: suppliesClasses)
        let resilientBase = ClassImage.kit.type(.swiftClass, "ResilientBase")
        let subclasses = [client("InnerPanel"), client("OuterPanel")]

        for name in ["RelationshipKit.ResilientBase", "ResilientBase", "_TtC15RelationshipKit13ResilientBase", resilientBase.name] {
            #expect(graph.types(named: name) == [resilientBase], "\(name)")
        }
        #expect(graph.directSubclasses(of: resilientBase) == subclasses)
        for subclass in subclasses {
            #expect(try graph.superclassChain(of: subclass) == [resilientBase, .objcClass("NSObject")])
        }
        // The Swift name is no class of the Objective-C runtime's.
        #expect(graph.directSubclasses(of: .objcClass("RelationshipKit.ResilientBase")).isEmpty)
        for type in graph.declaredTypes where type.kind != .objcClass && type.kind != .objcProtocol {
            #expect(graph.types(named: type.qualifiedName).allSatisfy { $0.kind != .objcClass }, "\(type.qualifiedName)")
        }
    }

    /// As in ``declaredSuperclass(reader:suppliesClasses:)``, without the image
    /// declaring it.
    @Test("the superclass of a class without a class object is no Objective-C class", arguments: Reader.allCases, [true, false])
    func undeclaredSuperclass(reader: Reader, suppliesClasses: Bool) async throws {
        let graph = try await TypeRelationshipsFixture.graph(ofClassImages: [.client], readBy: reader, suppliesClasses: suppliesClasses)
        let resilientBase = RelatedType.swift(.swiftClass, "ResilientBase", moduleName: ClassImage.kit.rawValue, imagePath: nil)

        for name in ["RelationshipKit.ResilientBase", "ResilientBase"] {
            #expect(graph.types(named: name) == [resilientBase], "\(name)")
        }
        #expect(graph.directSubclasses(of: resilientBase) == [client("InnerPanel"), client("OuterPanel")])
        #expect(try graph.superclassChain(of: .objcClass("RCRenamedPanel", inImageAt: ClassImage.client.path)) == [resilientBase])
    }

    @Test("no answer depends on whether the Objective-C table is told of the classes", arguments: Reader.allCases)
    func suppliedClasses(reader: Reader) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader, suppliesClasses: false)
        let suppliedGraph = try await TypeRelationshipsFixture.graph(readBy: reader, suppliesClasses: true)

        let types = graph.declaredTypes + ["NSObject", "RCDragging", "RCDropping", "RVSharing"].flatMap { [RelatedType.objcClass($0), .objcProtocol($0)] }
        for type in types {
            #expect(graph.directSubclasses(of: type) == suppliedGraph.directSubclasses(of: type), "\(type.qualifiedName)")
            #expect(graph.conformers(to: type) == suppliedGraph.conformers(to: type), "\(type.qualifiedName)")
            #expect(try graph.superclassChain(of: type) == suppliedGraph.superclassChain(of: type), "\(type.qualifiedName)")
            #expect(try graph.ancestors(of: type) == suppliedGraph.ancestors(of: type), "\(type.qualifiedName)")
            #expect(try graph.descendants(of: type) == suppliedGraph.descendants(of: type), "\(type.qualifiedName)")
            for name in [type.name, type.qualifiedName] {
                #expect(graph.types(named: name) == suppliedGraph.types(named: name), "\(name)")
            }
        }
    }

    @Test("the two directions of every relationship agree", arguments: Reader.allCases, [true, false])
    func directionsAgree(reader: Reader, suppliesClasses: Bool) async throws {
        let graph = try await TypeRelationshipsFixture.graph(readBy: reader, suppliesClasses: suppliesClasses)

        let relationshipCount = try graph.expectDirectionsToAgree()
        #expect(relationshipCount > 20)
    }
}
