@_spi(Support) @testable import SwiftDeclaration
@_spi(Support) @testable import SwiftIndexing
import Demangling
import Foundation
import MachOKit
import OrderedCollections
@testable import MachOSwiftSection
import SwiftSectionFixtureSupport
import SwiftSectionTestingSupport
import Testing

/// `SwiftDeclarationIndexer.classInheritanceTable`: the superclass of every
/// class the indexer's own image declares, under each name a reader may look
/// the superclass up by.
///
/// Indexes `SwiftFixtureDependency`, whose per-image caches another suite
/// asserts the eviction of.
@Suite(ExclusiveImageAccess(.SwiftFixtureDependency))
struct ClassInheritanceTableTests {
    private func preparedFixtureIndexer(eventHandlers: [any SwiftIndexEvents.Handler] = []) async throws -> SwiftDeclarationIndexer<MachOFile> {
        let indexer = SwiftDeclarationIndexer(eventHandlers: eventHandlers, in: try HostSlice.machOFile(at: MachOFileName.SwiftFixture.url))
        try await indexer.prepare()
        return indexer
    }

    private func typeName(named declaredName: String, in indexer: SwiftDeclarationIndexer<MachOFile>) throws -> TypeName {
        try #require(indexer.allTypeDefinitions.keys.first { $0.declaredNameForTesting == declaredName }, "no type named \(declaredName)")
    }

    private func superclass(ofClassNamed declaredName: String, in indexer: SwiftDeclarationIndexer<MachOFile>) throws -> ClassInheritanceTable.Superclass {
        let className = try typeName(named: declaredName, in: indexer)
        return try #require(indexer.classInheritanceTable.superclassesByClassName[className], "\(declaredName) is not in the table")
    }

    private func inheritedClass(ofClassNamed declaredName: String, in indexer: SwiftDeclarationIndexer<MachOFile>) throws -> ClassInheritanceTable.InheritedClass {
        guard case .inherits(let inheritedClass) = try superclass(ofClassNamed: declaredName, in: indexer) else {
            throw MissingSuperclass(declaredName: declaredName)
        }
        return inheritedClass
    }

    /// A synchronous function, so that it picks `mangleAsString`'s synchronous
    /// form for the `async` tests.
    private func mangledName(of typeName: TypeName) throws -> String {
        try mangleAsString(typeName.node)
    }

    private struct MissingSuperclass: Error {
        let declaredName: String
    }

    /// Puts a class whose wrapper cannot be read in place of `declaredName`'s:
    /// a real descriptor's layout wrapped far past the end of the file.
    private func makeClassUnreadable(named declaredName: String, in indexer: SwiftDeclarationIndexer<MachOFile>) throws {
        let className = try typeName(named: declaredName, in: indexer)
        guard case .class(let classDescriptor)? = indexer.allTypeDefinitions[className]?.typeContextDescriptorWrapper else {
            throw MissingSuperclass(declaredName: declaredName)
        }
        indexer.currentStorage.allTypeDefinitions[className] = TypeDefinition(
            typeContextDescriptorWrapper: .class(ClassDescriptor(layout: classDescriptor.layout, offset: 0x0FFF_FFF0)),
            typeName: className,
            isSpecialized: false
        )
        indexer.allStorageCache = .init()
    }

    // MARK: - What a class inherits from

    @Test("a root class, an unreadable class and a subclass read differently")
    func superclassStatesAreDistinct() async throws {
        let collector = SwiftIndexEventCollector()
        let indexer = try await preparedFixtureIndexer(eventHandlers: [collector])
        try makeClassUnreadable(named: "FinalClassTest", in: indexer)

        guard case .root = try superclass(ofClassNamed: "ClassTest", in: indexer) else {
            Issue.record("ClassTest declares no superclass")
            return
        }
        guard case .unreadable = try superclass(ofClassNamed: "FinalClassTest", in: indexer) else {
            Issue.record("FinalClassTest's descriptor cannot be read")
            return
        }
        #expect(try inheritedClass(ofClassNamed: "SubclassTest", in: indexer).typeName == typeName(named: "ClassTest", in: indexer))
        #expect(collector.degradationSources.contains(.subclassMap))
        #expect(collector.degradationSubjects.contains(try typeName(named: "FinalClassTest", in: indexer).name))
    }

    @Test("only classes are in the table, and every class of the image is")
    func tableCoversEveryClass() async throws {
        let indexer = try await preparedFixtureIndexer()

        #expect(Array(indexer.classInheritanceTable.superclassesByClassName.keys) == indexer.allTypeDefinitions.keys.filter { $0.kind == .class })
    }

    @Test("a superclass without generic arguments has one mangled name, its own")
    func nonGenericSuperclassNames() async throws {
        let indexer = try await preparedFixtureIndexer()
        let superclassName = try typeName(named: "ClassTest", in: indexer)
        let inheritedClass = try inheritedClass(ofClassNamed: "SubclassTest", in: indexer)

        #expect(try inheritedClass.mangledName == mangledName(of: superclassName))
        #expect(inheritedClass.nominalMangledName == inheritedClass.mangledName)
        #expect(inheritedClass.qualifiedName == "SwiftFixture.Classes.ClassTest")
        #expect(inheritedClass.objcClassName == nil)
    }

    @Test("a superclass bound to generic arguments has a mangled name with them and one without")
    func boundGenericSuperclassNames() async throws {
        let indexer = try await preparedFixtureIndexer()
        let genericClassName = try typeName(named: "GenericBaseClass", in: indexer)
        let inheritedClass = try inheritedClass(ofClassNamed: "ConcreteGenericSuperclassSubclass", in: indexer)

        #expect(inheritedClass.typeName.name(using: .interface) == "SwiftFixture.GenericFieldLayout.GenericBaseClass<Swift.Int>")
        #expect(inheritedClass.qualifiedName == genericClassName.name)
        #expect(try inheritedClass.mangledName == mangledName(of: inheritedClass.typeName))
        #expect(inheritedClass.mangledName != inheritedClass.nominalMangledName)
        #expect(try inheritedClass.nominalMangledName == mangledName(of: genericClassName))
    }

    @Test("a superclass imported from Objective-C carries its runtime name")
    func objectiveCSuperclassNames() async throws {
        let indexer = try await preparedFixtureIndexer()
        let inheritedClass = try inheritedClass(ofClassNamed: "ExternalObjCSubclassTest", in: indexer)

        #expect(inheritedClass.objcClassName == "NSObject")
        #expect(inheritedClass.qualifiedName == "__C.NSObject")
        #expect(inheritedClass.mangledName == "So8NSObjectC")
        #expect(inheritedClass.nominalMangledName == "So8NSObjectC")
    }

    @Test("a resilient superclass, declared in another image, has the names that image gives it")
    func resilientSuperclassNames() async throws {
        let indexer = try await preparedFixtureIndexer()
        let dependencyIndexer = SwiftDeclarationIndexer(in: try HostSlice.machOFile(at: MachOFileName.SwiftFixtureDependency.url))
        try await dependencyIndexer.prepare()
        let superclassName = try typeName(named: "ResilientBase", in: dependencyIndexer)
        let inheritedClass = try inheritedClass(ofClassNamed: "ResilientChild", in: indexer)

        #expect(inheritedClass.typeName == superclassName)
        #expect(try inheritedClass.mangledName == mangledName(of: superclassName))
        #expect(inheritedClass.objcClassName == nil)
    }

    @Test("every generic level of a nested superclass is unbound in its nominal name")
    func nestedGenericSuperclassNames() async throws {
        let libraryURL = try FixtureCompiler.shared.dynamicLibrary(
            named: "NestedGenericSuperclassFixture",
            language: .swift,
            source: """
            public class Outer<OuterElement> {
                open class Inner {}
                open class GenericInner<InnerElement> {}
            }
            public final class InnerSubclass: Outer<Int>.Inner {}
            public final class GenericInnerSubclass: Outer<Int>.GenericInner<String> {}
            """
        )
        let indexer = SwiftDeclarationIndexer(in: try HostSlice.machOFile(at: libraryURL))
        try await indexer.prepare()

        let innerSuperclass = try inheritedClass(ofClassNamed: "InnerSubclass", in: indexer)
        #expect(try innerSuperclass.nominalMangledName == mangledName(of: typeName(named: "Inner", in: indexer)))
        #expect(innerSuperclass.mangledName != innerSuperclass.nominalMangledName)

        let genericInnerSuperclass = try inheritedClass(ofClassNamed: "GenericInnerSubclass", in: indexer)
        #expect(try genericInnerSuperclass.nominalMangledName == mangledName(of: typeName(named: "GenericInner", in: indexer)))
        #expect(genericInnerSuperclass.mangledName != genericInnerSuperclass.nominalMangledName)
    }

    // MARK: - Lifetime

    @Test("a sub-indexer's classes stay out, and adding one does not read the image again")
    func subIndexersLeaveTheTableAlone() async throws {
        let collector = SwiftIndexEventCollector()
        let indexer = try await preparedFixtureIndexer(eventHandlers: [collector])
        try makeClassUnreadable(named: "FinalClassTest", in: indexer)
        let classNames = Array(indexer.classInheritanceTable.superclassesByClassName.keys)
        let reportCount = collector.degradationSources.count { $0 == .subclassMap }
        try #require(reportCount == 1, "one walk reports the unreadable class once")

        let dependencyIndexer = SwiftDeclarationIndexer(in: try HostSlice.machOFile(at: MachOFileName.SwiftFixtureDependency.url))
        try await dependencyIndexer.prepare()
        indexer.addSubIndexer(dependencyIndexer)
        #expect(Array(indexer.classInheritanceTable.superclassesByClassName.keys) == classNames)
        indexer.removeSubIndexer(dependencyIndexer)
        #expect(Array(indexer.classInheritanceTable.superclassesByClassName.keys) == classNames)

        #expect(collector.degradationSources.count { $0 == .subclassMap } == reportCount)
    }

    @Test("a configuration change that indexes the image again also rebuilds the table")
    func reindexingRebuildsTheTable() async throws {
        let indexer = try await preparedFixtureIndexer()
        try makeClassUnreadable(named: "SubclassTest", in: indexer)
        guard case .unreadable = try superclass(ofClassNamed: "SubclassTest", in: indexer) else {
            Issue.record("SubclassTest's descriptor cannot be read")
            return
        }

        var configuration = indexer.configuration
        configuration.showCImportedTypes.toggle()
        try await indexer.updateConfiguration(configuration)

        #expect(try inheritedClass(ofClassNamed: "SubclassTest", in: indexer).typeName == typeName(named: "ClassTest", in: indexer))
    }
}
