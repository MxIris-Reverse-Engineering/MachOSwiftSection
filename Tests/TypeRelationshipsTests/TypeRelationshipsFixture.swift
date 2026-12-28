import Foundation
import MachOKit
import MachOSwiftSection
import ObjCIndexing
import ObjCMetadataSource
@_spi(Support) import SwiftIndexing
import SwiftSectionFixtureSupport
import SwiftSectionTestingSupport
import Testing
@_spi(Support) @testable import TypeRelationships

/// Two images compiled while the tests run: a base, and one that subclasses,
/// conforms to and extends what the base declares. Every kind of relationship
/// is there within one image and across the two, and some name types of images
/// no test indexes (`NSOperationQueue`, `Swift.CustomStringConvertible`).
///
/// No type shares a word with its module's name: a mangled name spells a
/// repeated word as a reference to the first one, and without any the tests
/// can write out the names they expect (``RelatedType/base(_:_:)``).
enum TypeRelationshipsFixture {
    enum Image: String, CaseIterable {
        case base = "RelationshipBase"
        case dependent = "RelationshipDependent"

        /// What the tables are filed under: not where the file is, as for a
        /// host that knows an image by another path than the reader reports.
        var path: String { "/Fixture/\(rawValue)" }
    }

    enum Reader: String, CaseIterable, CustomTestStringConvertible {
        case file
        case loadedImage

        var testDescription: String { rawValue }
    }

    private static let baseSource = """
    import Foundation

    public protocol Readable {}
    public protocol Writable: Readable {}
    @objc public protocol Observing: NSObjectProtocol { func observe() }
    @objc(RBDelegating) public protocol RBDelegating {}

    open class Root { public init() {} }
    open class PlainView: NSObject { public override init() { super.init() } }
    @objc(RBPanel) open class RenamedPanel: PlainView {}
    open class Box<Element> { public init() {} }
    open class Cabinet { public init() {} }
    open class Drawer { public init() {} }

    public struct Value: Writable {}
    public struct Token {}
    """

    private static let dependentSource = """
    import Foundation
    import RelationshipBase

    public protocol Marking: Writable {}
    public protocol Watching: Observing, Readable {}

    public class SidePanel: RenamedPanel, Observing, Marking { public func observe() {} }
    @objc(RDButton) public class RenamedButton: PlainView {}
    public class Leaf: Root, CustomStringConvertible { public var description: String { "" } }
    public class GenericView<Content>: PlainView {}
    public class IntegerBox: Box<Int> {}
    public class Queue: OperationQueue, @unchecked Sendable {}
    public class AttributedText: NSMutableAttributedString, @unchecked Sendable {}
    public class PlainFormatter: Formatter, @unchecked Sendable {}
    public class GenericFormatter<Content>: Formatter, @unchecked Sendable {}
    public class OakCabinet: Cabinet {}

    public struct Token: Marking {}
    public enum Choice: Marking { case first }
    extension Value: Marking {}
    extension NSDate: Marking {}
    extension NSData: Observing { public func observe() {} }
    extension Cabinet: RBDelegating {}
    extension Drawer: RBDelegating {}

    public struct Holder {
        public func makeVisitor(of value: Swift.Int) -> Any {
            struct Visitor: Marking {}
            return Visitor()
        }
    }
    """

    /// The base's module, which the dependent image is compiled against; its library is
    /// where `FixtureCompiler` puts it.
    private static let moduleDirectory = makeModuleDirectory()

    /// A new directory for `.swiftmodule` files, among the libraries, which are
    /// gone when the process exits.
    static func makeModuleDirectory() -> URL {
        let directory = FixtureCompiler.shared.productsDirectory.appendingPathComponent("Modules-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static func libraryURL(of image: Image) throws -> URL {
        switch image {
        case .base:
            return try FixtureCompiler.shared.dynamicLibrary(
                named: image.rawValue,
                language: .swift,
                source: baseSource,
                arguments: ["-swift-version", "5", "-emit-module", "-emit-module-path", moduleDirectory.appendingPathComponent("\(image.rawValue).swiftmodule").path]
            )
        case .dependent:
            let baseDirectory = try libraryURL(of: .base).deletingLastPathComponent().path
            return try FixtureCompiler.shared.dynamicLibrary(
                named: image.rawValue,
                language: .swift,
                source: dependentSource,
                arguments: [
                    "-swift-version", "5",
                    "-I", moduleDirectory.path,
                    "-L", baseDirectory, "-l\(Image.base.rawValue)",
                    "-Xlinker", "-rpath", "-Xlinker", baseDirectory,
                ]
            )
        }
    }

    static func machOFile(of image: Image) throws -> MachOFile {
        try HostSlice.machOFile(at: libraryURL(of: image))
    }

    /// Loading the dependent image loads the base with it.
    static func loadedImage(of image: Image) throws -> MachOImage {
        try #require(dlopen(libraryURL(of: .dependent).path, RTLD_NOW) != nil, "the dependent image does not load")
        return try #require(MachOImage(name: "lib\(image.rawValue)"), "\(image.rawValue) is not loaded")
    }

    // MARK: - Tables

    /// The two tables of one image.
    struct Tables {
        let objcTable: ObjCRelationshipTable
        let swiftTable: SwiftRelationshipTable
    }

    static func tables(of image: Image, readBy reader: Reader) async throws -> Tables {
        switch reader {
        case .file: try await tables(of: machOFile(of: image), imagePath: image.path)
        case .loadedImage: try await tables(of: loadedImage(of: image), imagePath: image.path)
        }
    }

    private static func tables<MachO: MachOSwiftSectionRepresentableWithCache & ObjCMetadataSource>(of machO: MachO, imagePath: String) async throws -> Tables {
        try await Tables(
            objcTable: objcTable(of: machO, imagePath: imagePath),
            swiftTable: swiftTable(of: machO, imagePath: imagePath)
        )
    }

    static func swiftTable(of machO: some MachOSwiftSectionRepresentableWithCache, imagePath: String, showsImportedTypes: Bool = false) async throws -> SwiftRelationshipTable {
        let indexer = SwiftDeclarationIndexer(configuration: SwiftDeclarationIndexConfiguration(showCImportedTypes: showsImportedTypes), in: machO)
        try await indexer.prepare()
        return try await SwiftRelationshipTable(indexer: indexer, imagePath: imagePath)
    }

    static func objcTable(of machO: some ObjCMetadataSource, imagePath: String, suppliedClasses: [ObjCSuppliedClass] = []) async throws -> ObjCRelationshipTable {
        let indexer = ObjCInterfaceIndexer(machO: machO, imagePath: imagePath, suppliedClasses: suppliedClasses, recordsRelationships: true)
        try await indexer.prepare()
        return try #require(indexer.relationshipTable)
    }

    /// The table of a library with one class, written in Objective-C.
    static func objcTable(declaringClassNamed className: String, imagePath: String) async throws -> ObjCRelationshipTable {
        try await objcTable(ofLibraryNamed: "RelationshipObjC\(className)", imagePath: imagePath, source: """
        #import <Foundation/Foundation.h>
        @interface \(className) : NSObject
        @end
        @implementation \(className)
        @end
        """)
    }

    /// The table of a library with a root class of its own by this name, to
    /// stand in for the image that declares the real one. Read as a file and
    /// never loaded.
    static func objcTable(declaringRootClassNamed className: String, imagePath: String) async throws -> ObjCRelationshipTable {
        try await objcTable(ofLibraryNamed: "RelationshipRoot\(className)", imagePath: imagePath, source: """
        __attribute__((objc_root_class)) @interface \(className)
        @end
        @implementation \(className)
        @end
        """)
    }

    // MARK: - Categories

    /// The images of a class written in Objective-C, `RODocument`.
    enum CategoryImage: String, CaseIterable {
        /// Declares the class and extends it by a category the linker was told
        /// to leave apart, as the compiler driver does not by default.
        case declaring = "RelationshipObjCDeclaring"

        /// Extends the class of the declaring image.
        case extending = "RelationshipObjCExtending"

        /// Declares another class by the name and extends that one.
        case homonymous = "RelationshipObjCHomonymous"

        var path: String { "/Fixture/\(rawValue)" }

        fileprivate var source: String {
            let declarations = """
            #import <Foundation/Foundation.h>
            @protocol ROArchiving
            @end
            @protocol ROExporting
            @end
            @protocol ROSharing
            @end
            @protocol ROUnrelated
            @end
            """
            let classInterface = """
            @interface RODocument : NSObject <ROArchiving>
            @end
            """
            let implementation = switch self {
            case .declaring: """
                \(classInterface)
                @implementation RODocument
                @end
                @interface RODocument (Exporting) <ROExporting>
                @end
                @implementation RODocument (Exporting)
                @end
                """
            case .extending: """
                \(classInterface)
                @interface RODocument (Sharing) <ROSharing, ROArchiving>
                @end
                @implementation RODocument (Sharing)
                @end
                """
            case .homonymous: """
                @interface RODocument : NSObject
                @end
                @implementation RODocument
                @end
                @interface RODocument (Unrelated) <ROUnrelated>
                @end
                @implementation RODocument (Unrelated)
                @end
                """
            }
            return declarations + "\n" + implementation
        }

        fileprivate func libraryURL() throws -> URL {
            var arguments = ["-framework", "Foundation", "-Wl,-no_objc_category_merging"]
            if self == .extending {
                let declaringDirectory = try Self.declaring.libraryURL().deletingLastPathComponent().path
                arguments += ["-L", declaringDirectory, "-l\(Self.declaring.rawValue)", "-Wl,-rpath,\(declaringDirectory)"]
            }
            return try FixtureCompiler.shared.dynamicLibrary(
                named: rawValue,
                language: .c,
                sourceFiles: [FixtureSourceFile(name: "\(rawValue).m", contents: source)],
                arguments: arguments
            )
        }
    }

    /// The graph of `images`, whose tables are Objective-C ones only.
    static func graph(ofCategoryImages images: [CategoryImage], readBy reader: Reader) async throws -> RelationshipGraph {
        var graph = RelationshipGraph()
        for image in images {
            let libraryURL = try image.libraryURL()
            switch reader {
            case .file:
                try await graph.insert(objcTable(of: HostSlice.machOFile(at: libraryURL), imagePath: image.path))
            case .loadedImage:
                try #require(dlopen(libraryURL.path, RTLD_NOW) != nil, "\(image.rawValue) does not load")
                try await graph.insert(objcTable(of: #require(MachOImage(name: "lib\(image.rawValue)")), imagePath: image.path))
            }
        }
        return graph
    }

    private static func objcTable(ofLibraryNamed libraryName: String, imagePath: String, source: String) async throws -> ObjCRelationshipTable {
        let libraryURL = try FixtureCompiler.shared.dynamicLibrary(
            named: libraryName,
            language: .c,
            sourceFiles: [FixtureSourceFile(name: "\(libraryName).m", contents: source)],
            arguments: ["-framework", "Foundation"]
        )
        return try await objcTable(of: HostSlice.machOFile(at: libraryURL), imagePath: imagePath)
    }

    /// The table of a library with two private protocols of one name, one in
    /// each source file: a class conforms to both, a struct to the first alone,
    /// each refines a protocol of its own, and the first is refined by another.
    static func swiftTableOfHomonymousProtocols() async throws -> SwiftRelationshipTable {
        let libraryURL = try FixtureCompiler.shared.dynamicLibrary(
            named: "RelationshipHomonyms",
            language: .swift,
            sourceFiles: [
                FixtureSourceFile(name: "First.swift", contents: """
                public class Conformer {}
                public protocol OfFirst {}
                private protocol Homonym: OfFirst {}
                private protocol Refining: Homonym {}
                extension Conformer: Homonym {}
                public struct FirstOnly: Homonym {}
                """),
                FixtureSourceFile(name: "Second.swift", contents: """
                public protocol OfSecond {}
                private protocol Homonym: OfSecond {}
                extension Conformer: Homonym {}
                """),
            ]
        )
        return try await swiftTable(of: HostSlice.machOFile(at: libraryURL), imagePath: "/Fixture/Homonyms")
    }

    /// The table of a loaded library that extends two types another library
    /// declares in an extension constrained by a marker protocol: `Inner`, which
    /// it conforms as well, and `Unconformed`, which it declares a type in. The
    /// conformance record and the declared type's context lead to the
    /// descriptor, which does not name that protocol; the symbols of the
    /// extension's members do.
    static func swiftTableOfImageExtendingConstrainedType() async throws -> SwiftRelationshipTable {
        let declaringModuleName = "RelationshipConstrainedDeclaring"
        let declaringLibraryURL = try FixtureCompiler.shared.dynamicLibrary(
            named: declaringModuleName,
            language: .swift,
            source: """
            public struct Free<Value> {}
            extension Free where Value: Sendable {
                public struct Inner<Element> {}
                public struct Unconformed<Element> {}
            }
            """,
            arguments: ["-swift-version", "5", "-emit-module", "-emit-module-path", moduleDirectory.appendingPathComponent("\(declaringModuleName).swiftmodule").path]
        )
        let declaringDirectory = declaringLibraryURL.deletingLastPathComponent().path
        let extendingModuleName = "RelationshipConstrainedExtending"
        let extendingLibraryURL = try FixtureCompiler.shared.dynamicLibrary(
            named: extendingModuleName,
            language: .swift,
            source: """
            import \(declaringModuleName)

            public protocol Sorting {}
            extension Free.Inner: Sorting {}
            extension Free.Inner { public func added() {} }
            extension Free.Unconformed {
                public struct Nested {}
                public func added() {}
            }
            """,
            arguments: [
                "-swift-version", "5",
                "-I", moduleDirectory.path,
                "-L", declaringDirectory, "-l\(declaringModuleName)",
                "-Xlinker", "-rpath", "-Xlinker", declaringDirectory,
            ]
        )
        try #require(dlopen(extendingLibraryURL.path, RTLD_NOW) != nil, "\(extendingModuleName) does not load")
        return try await swiftTable(of: #require(MachOImage(name: "lib\(extendingModuleName)")), imagePath: "/Fixture/\(extendingModuleName)")
    }

    /// The graph of `images`, both languages each.
    static func graph(of images: [Image] = Image.allCases, readBy reader: Reader) async throws -> RelationshipGraph {
        var graph = RelationshipGraph()
        for image in images {
            let tables = try await tables(of: image, readBy: reader)
            graph.insert(tables.objcTable)
            graph.insert(tables.swiftTable)
        }
        return graph
    }
}

// MARK: - Expected Types

/// Types of the fixture, spelled as the tests expect the library to.
extension RelatedType {
    static func base(_ kind: Kind, _ declaredName: String) -> RelatedType {
        swift(kind, declaredName, module: .base, isDeclared: true)
    }

    /// A type of the base as a graph without the base knows it.
    static func undeclaredBase(_ kind: Kind, _ declaredName: String) -> RelatedType {
        swift(kind, declaredName, module: .base, isDeclared: false)
    }

    static func dependent(_ kind: Kind, _ declaredName: String) -> RelatedType {
        swift(kind, declaredName, module: .dependent, isDeclared: true)
    }

    static func objcClass(_ runtimeName: String, in image: TypeRelationshipsFixture.Image? = nil) -> RelatedType {
        RelatedType(kind: .objcClass, name: runtimeName, qualifiedName: runtimeName, imagePath: image?.path)
    }

    static func objcProtocol(_ runtimeName: String, in image: TypeRelationshipsFixture.Image? = nil) -> RelatedType {
        RelatedType(kind: .objcProtocol, name: runtimeName, qualifiedName: runtimeName, imagePath: image?.path)
    }

    private static func swift(_ kind: Kind, _ declaredName: String, module: TypeRelationshipsFixture.Image, isDeclared: Bool) -> RelatedType {
        swift(kind, declaredName, moduleName: module.rawValue, imagePath: isDeclared ? module.path : nil)
    }

    static func swift(_ kind: Kind, _ declaredName: String, moduleName: String, imagePath: String?) -> RelatedType {
        let kindSuffix = switch kind {
        case .swiftClass, .objcClass: "C"
        case .swiftStruct: "V"
        case .swiftEnum: "O"
        case .swiftProtocol, .objcProtocol: "P"
        }
        return RelatedType(
            kind: kind,
            name: "\(moduleName.count)\(moduleName)\(declaredName.count)\(declaredName)\(kindSuffix)",
            qualifiedName: "\(moduleName).\(declaredName)",
            imagePath: imagePath
        )
    }
}

extension SwiftRelationshipTable {
    /// The types and protocols the image declares, in the table's order.
    var declaredTypes: [RelatedType] {
        types.declaredNames.compactMap(declaredType(named:))
    }
}
