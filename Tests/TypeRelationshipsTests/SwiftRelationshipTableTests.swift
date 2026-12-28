import MachOKit
import ObjCIndexing
@_spi(Support) import SwiftIndexing
import SwiftSectionTestingSupport
import Testing
@_spi(Support) @testable import TypeRelationships

/// `SwiftRelationshipTable`: what one image's own metadata says, whichever way
/// the image is read.
@Suite
struct SwiftRelationshipTableTests {
    typealias Reader = TypeRelationshipsFixture.Reader

    private func table(of image: TypeRelationshipsFixture.Image, readBy reader: Reader) async throws -> SwiftRelationshipTable {
        try await TypeRelationshipsFixture.tables(of: image, readBy: reader).swiftTable
    }

    // MARK: - Lifetime

    @Test("the indexer can go once the table exists")
    func tableDoesNotKeepTheIndexer() async throws {
        weak var weakIndexer: SwiftDeclarationIndexer<MachOFile>?
        func tableOfReleasedIndexer() async throws -> SwiftRelationshipTable {
            let indexer = SwiftDeclarationIndexer(in: try TypeRelationshipsFixture.machOFile(of: .dependent))
            try await indexer.prepare()
            weakIndexer = indexer
            return try await SwiftRelationshipTable(indexer: indexer, imagePath: "/Fixture/Released")
        }

        let table = try await tableOfReleasedIndexer()

        #expect(weakIndexer == nil)
        #expect(table.imagePath == "/Fixture/Released")
        #expect(table.superclass(ofClassNamed: RelatedType.dependent(.swiftClass, "Leaf").name) == .undeclaredBase(.swiftClass, "Root"))
    }

    @Test("a cancelled task gets no table")
    func cancelledBuildThrows() async throws {
        let indexer = SwiftDeclarationIndexer(in: try TypeRelationshipsFixture.machOFile(of: .base))
        try await indexer.prepare()
        let build = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await SwiftRelationshipTable(indexer: indexer, imagePath: "/Fixture/Cancelled")
        }

        await #expect(throws: CancellationError.self) { try await build.value }
    }

    // MARK: - Declarations

    @Test("a declared type carries its image, its kind and both names", arguments: Reader.allCases)
    func declaredTypes(reader: Reader) async throws {
        let table = try await table(of: .dependent, readBy: reader)

        for type: RelatedType in [
            .dependent(.swiftClass, "SidePanel"),
            .dependent(.swiftClass, "GenericView"),
            .dependent(.swiftStruct, "Token"),
            .dependent(.swiftEnum, "Choice"),
            .dependent(.swiftProtocol, "Marking"),
        ] {
            #expect(table.declaredType(named: type.name) == type)
        }
        #expect(table.declaredProtocol(withQualifiedName: "RelationshipDependent.Marking") == .dependent(.swiftProtocol, "Marking"))
        #expect(table.declaredType(named: RelatedType.base(.swiftClass, "Root").name) == nil)
        #expect(table.referencedProtocols(withQualifiedName: "RelationshipBase.Writable") == [.undeclaredBase(.swiftProtocol, "Writable")])
        #expect(table.referencedProtocols(withQualifiedName: "RelationshipDependent.Marking").isEmpty)
    }

    // MARK: - Superclasses

    @Test("a superclass is named whichever image and language declare it", arguments: Reader.allCases)
    func superclasses(reader: Reader) async throws {
        let table = try await table(of: .dependent, readBy: reader)
        func superclass(of className: String) -> RelatedType? {
            table.superclass(ofClassNamed: RelatedType.dependent(.swiftClass, className).name)
        }

        #expect(superclass(of: "Leaf") == .undeclaredBase(.swiftClass, "Root"))
        #expect(superclass(of: "GenericView") == .undeclaredBase(.swiftClass, "PlainView"))
        // The runtime name, without the `__C` module it is imported from.
        #expect(superclass(of: "Queue") == .objcClass("NSOperationQueue"))
        // The generic class itself, without the arguments.
        #expect(superclass(of: "IntegerBox") == .undeclaredBase(.swiftClass, "Box"))

        let baseTable = try await self.table(of: .base, readBy: reader)
        #expect(baseTable.superclass(ofClassNamed: RelatedType.base(.swiftClass, "RenamedPanel").name) == .base(.swiftClass, "PlainView"))
        #expect(baseTable.superclass(ofClassNamed: RelatedType.base(.swiftClass, "Root").name) == nil)
    }

    @Test("a class is found from its superclass, bound or not", arguments: Reader.allCases)
    func subclasses(reader: Reader) async throws {
        let table = try await table(of: .dependent, readBy: reader)

        #expect(table.directSubclasses(ofSwiftClassNamed: RelatedType.base(.swiftClass, "Root").name) == [.dependent(.swiftClass, "Leaf")])
        #expect(Set(table.directSubclasses(ofSwiftClassNamed: RelatedType.base(.swiftClass, "PlainView").name)) == [
            .dependent(.swiftClass, "RenamedButton"), .dependent(.swiftClass, "GenericView"),
        ])
        #expect(table.directSubclasses(ofObjCClassNamed: "NSOperationQueue") == [.dependent(.swiftClass, "Queue")])
        #expect(table.directSubclasses(ofSwiftClassNamed: "16RelationshipBase3BoxC") == [.dependent(.swiftClass, "IntegerBox")])
        #expect(table.directSubclasses(ofSwiftClassNamed: "16RelationshipBase3BoxCySiG") == [.dependent(.swiftClass, "IntegerBox")])
    }

    // MARK: - Conformances

    @Test("a protocol's conformers include the types of other images this one extends", arguments: Reader.allCases)
    func conformers(reader: Reader) async throws {
        let conformers = try await table(of: .dependent, readBy: reader).conformers(toProtocolNamed: RelatedType.dependent(.swiftProtocol, "Marking").name)
        let localTypes = conformers.filter { $0.qualifiedName.contains("Visitor") }

        #expect(localTypes.map(\.kind) == [.swiftStruct])
        #expect(Set(conformers).subtracting(localTypes) == [
            .dependent(.swiftClass, "SidePanel"),
            .dependent(.swiftStruct, "Token"),
            .dependent(.swiftEnum, "Choice"),
            .undeclaredBase(.swiftStruct, "Value"),
            .objcClass("NSDate"),
        ])
    }

    @Test("another image's type the image refers to twice is one type, however the two spell it", arguments: ["Inner", "Unconformed"])
    func constrainedTypeOfAnotherImage(typeName: String) async throws {
        let table = try await TypeRelationshipsFixture.swiftTableOfImageExtendingConstrainedType()
        var graph = RelationshipGraph()
        graph.insert(table)
        let types = graph.types(named: typeName)
        #expect(types.count == 1, "\(types)")
        #expect(types.map(\.imagePath) == [nil])
    }

    @Test("a type's protocols are the ones it declares, not those they refine", arguments: Reader.allCases)
    func conformedProtocols(reader: Reader) async throws {
        let table = try await table(of: .dependent, readBy: reader)

        #expect(table.conformedProtocols(ofTypeNamed: RelatedType.dependent(.swiftClass, "Leaf").name) == [
            RelatedType(kind: .swiftProtocol, name: "s23CustomStringConvertibleP", qualifiedName: "Swift.CustomStringConvertible", imagePath: nil),
        ])
        // Conforming to `Marking` takes a record for each protocol it refines.
        #expect(Set(table.conformedProtocols(ofTypeNamed: RelatedType.dependent(.swiftStruct, "Token").name)) == [
            .dependent(.swiftProtocol, "Marking"), .undeclaredBase(.swiftProtocol, "Writable"), .undeclaredBase(.swiftProtocol, "Readable"),
        ])
    }

    // MARK: - Protocol Refinements

    @Test("a refinement reads both ways, across images and languages", arguments: Reader.allCases)
    func refinedProtocols(reader: Reader) async throws {
        let table = try await table(of: .dependent, readBy: reader)
        let observingRuntimeName = "_TtP16RelationshipBase9Observing_"

        #expect(table.refinedProtocols(ofProtocolNamed: RelatedType.dependent(.swiftProtocol, "Marking").name) == [.undeclaredBase(.swiftProtocol, "Writable")])
        #expect(Set(table.refinedProtocols(ofProtocolNamed: RelatedType.dependent(.swiftProtocol, "Watching").name)) == [
            .objcProtocol(observingRuntimeName), .undeclaredBase(.swiftProtocol, "Readable"),
        ])
        #expect(table.protocols(refiningSwiftProtocolNamed: RelatedType.base(.swiftProtocol, "Writable").name) == [.dependent(.swiftProtocol, "Marking")])
        #expect(table.protocols(refiningObjCProtocolNamed: observingRuntimeName) == [.dependent(.swiftProtocol, "Watching")])

        let baseTable = try await self.table(of: .base, readBy: reader)
        #expect(baseTable.refinedProtocols(ofProtocolNamed: RelatedType.base(.swiftProtocol, "Writable").name) == [.base(.swiftProtocol, "Readable")])
    }

    // MARK: - Recorded Names

    /// Each of them is a key of one kind of relationship. A graph passes over
    /// an image for a name its table does not list.
    @Test("the names a table answers about include those of every kind of relationship", arguments: Reader.allCases)
    func recordedNames(reader: Reader) async throws {
        let names = try await table(of: .dependent, readBy: reader).recordedNames

        #expect(names.isSuperset(of: [
            RelatedType.dependent(.swiftStruct, "Token").name,
            // Superclasses.
            RelatedType.base(.swiftClass, "Root").name, "NSFormatter",
            // A type of another image and a protocol conformed to.
            "NSDate", "s23CustomStringConvertibleP",
            // Refined protocols, and a protocol by its qualified name.
            RelatedType.base(.swiftProtocol, "Writable").name, "_TtP16RelationshipBase9Observing_", "RelationshipBase.Writable",
            // The runtime name of a class.
            "RDButton",
        ]))
        #expect(!names.contains("NSOperation"))
    }

    // MARK: - Objective-C Pairs

    @Test("a class with a class object is paired with its runtime name", arguments: Reader.allCases)
    func classPairs(reader: Reader) async throws {
        let table = try await table(of: .dependent, readBy: reader)

        for (declaredName, runtimeName) in [
            ("RenamedButton", "RDButton"),
            ("SidePanel", "_TtC21RelationshipDependent9SidePanel"),
            ("Leaf", "_TtC21RelationshipDependent4Leaf"),
        ] {
            let mangledName = RelatedType.dependent(.swiftClass, declaredName).name
            #expect(table.objcClassName(ofSwiftClassNamed: mangledName) == runtimeName)
            #expect(table.swiftClassName(ofObjCClassNamed: runtimeName) == mangledName)
        }
        // A generic class and one with a generic superclass have none.
        #expect(table.objcClassName(ofSwiftClassNamed: RelatedType.dependent(.swiftClass, "GenericView").name) == nil)
        #expect(table.objcClassName(ofSwiftClassNamed: RelatedType.dependent(.swiftClass, "IntegerBox").name) == nil)
        // Another image's class, which this one only subclasses.
        #expect(table.swiftClassName(ofObjCClassNamed: "RBPanel") == nil)
    }

    @Test("an @objc protocol is paired in the image declaring it, not in one carrying a copy", arguments: Reader.allCases)
    func protocolPairs(reader: Reader) async throws {
        let baseTable = try await table(of: .base, readBy: reader)
        let observing = RelatedType.base(.swiftProtocol, "Observing")
        let observingRuntimeName = "_TtP16RelationshipBase9Observing_"

        #expect(Set(baseTable.objcProtocolNames) == [observingRuntimeName, "RBDelegating"])
        #expect(baseTable.objcProtocolName(ofSwiftProtocolNamed: observing.name) == observingRuntimeName)
        #expect(baseTable.swiftProtocolName(ofObjCProtocolNamed: observingRuntimeName) == observing.name)
        #expect(baseTable.declaredType(named: observing.name) == observing)
        #expect(baseTable.objcProtocolName(ofSwiftProtocolNamed: RelatedType.base(.swiftProtocol, "Readable").name) == nil)

        let dependentTables = try await TypeRelationshipsFixture.tables(of: .dependent, readBy: reader)
        try #require(dependentTables.objcTable.adoptedProtocolNames(ofProtocolNamed: observingRuntimeName) != nil, "the dependent image carries no copy")
        #expect(dependentTables.swiftTable.objcProtocolNames.isEmpty)
        #expect(dependentTables.swiftTable.swiftProtocolName(ofObjCProtocolNamed: observingRuntimeName) == nil)
    }
}
