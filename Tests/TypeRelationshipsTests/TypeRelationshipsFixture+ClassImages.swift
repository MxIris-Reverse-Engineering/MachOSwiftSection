import Foundation
import MachOKit
import MachOSwiftSection
import ObjCIndexing
import ObjCMetadataSource
@_spi(Support) import SwiftIndexing
import SwiftSectionFixtureSupport
import Testing
@_spi(Support) @testable import TypeRelationships

extension TypeRelationshipsFixture {
    /// The images of Swift classes that have no class object: generic ones,
    /// and those with a generic or a resilient class among their ancestors.
    enum ClassImage: String, CaseIterable {
        /// Built for library evolution, so its class is resilient to the client.
        case kit = "RelationshipKit"

        case client = "RelationshipClient"

        /// Extends the client's classes, by a category each.
        case guest = "RelationshipVisitor"

        var path: String { "/Fixture/\(rawValue)" }

        fileprivate var sourceFiles: [FixtureSourceFile] {
            switch self {
            case .kit: [
                    FixtureSourceFile(name: "Kit.swift", contents: """
                    import Foundation

                    open class ResilientBase: NSObject { public override init() { super.init() } }
                    """),
                ]
            case .client: [
                    FixtureSourceFile(name: "First.swift", contents: """
                    import Foundation
                    import RelationshipKit

                    public protocol Marking {}
                    @objc(RCDragging) public protocol RCDragging {}
                    @objc(RCDropping) public protocol RCDropping {}

                    // The one with a class object.
                    public class Slider: NSObject, RCDragging {}
                    public class GenericPanel<Content>: NSObject, Marking, RCDragging {}
                    public class WidePanel: GenericPanel<Int>, RCDropping {}
                    public class OuterPanel: ResilientBase, Marking, RCDragging {}
                    @objc(RCRenamedPanel) public class InnerPanel: ResilientBase, RCDropping {}
                    public class LowerPanel: OuterPanel, RCDropping {}

                    // The extension is a category on the class's stub.
                    @objc(RCResizing) public protocol RCResizing {}
                    public class ExtendedPanel: LowerPanel {}
                    extension ExtendedPanel: RCResizing {}

                    // Adopts a protocol another image declares.
                    public class GenericOwner<Content>: NSObject, NSCacheDelegate {}

                    // On the native object model.
                    public class GenericRoot<Content>: RCDragging {}
                    public class WideRoot: GenericRoot<Int>, RCDropping {}

                    private class Homonym<Content>: NSObject, RCDragging {}
                    public func makeFirst() -> NSObject { Homonym<Int>() }
                    """),
                    FixtureSourceFile(name: "Second.swift", contents: """
                    import Foundation

                    private class Homonym<Content>: NSObject, RCDropping {}
                    public func makeSecond() -> NSObject { Homonym<Int>() }
                    """),
                ]
            case .guest: [
                    FixtureSourceFile(name: "Guest.swift", contents: """
                    import Foundation
                    import RelationshipClient
                    import RelationshipKit

                    @objc(RVSharing) public protocol RVSharing {}
                    extension Slider: RVSharing {}
                    extension WidePanel: RVSharing {}
                    extension WideRoot: RVSharing {}
                    extension OuterPanel: RVSharing {}
                    extension InnerPanel: RVSharing {}
                    """),
                ]
            }
        }

        private func libraryURL() throws -> URL {
            var arguments = [
                "-swift-version", "5",
                "-emit-module", "-emit-module-path", Self.moduleDirectory.appendingPathComponent("\(rawValue).swiftmodule").path,
            ]
            let linkedImages: [ClassImage] = switch self {
            case .kit: []
            case .client: [.kit]
            case .guest: [.kit, .client]
            }
            if self == .kit {
                arguments.append("-enable-library-evolution")
            }
            for linkedImage in linkedImages {
                let directory = try linkedImage.libraryURL().deletingLastPathComponent().path
                arguments += ["-I", Self.moduleDirectory.path, "-L", directory, "-l\(linkedImage.rawValue)", "-Xlinker", "-rpath", "-Xlinker", directory]
            }
            return try FixtureCompiler.shared.dynamicLibrary(named: rawValue, language: .swift, sourceFiles: sourceFiles, arguments: arguments)
        }

        private static let moduleDirectory = TypeRelationshipsFixture.makeModuleDirectory()

        func type(_ kind: RelatedType.Kind, _ declaredName: String) -> RelatedType {
            .swift(kind, declaredName, moduleName: rawValue, imagePath: path)
        }

        fileprivate func machOFile(isStripped: Bool) throws -> MachOFile {
            try HostSlice.machOFile(at: isStripped ? CompiledFixtureCopies.strippedCopy(of: libraryURL()) : libraryURL())
        }

        /// Bound to the classes of the other images by the names a Swift 4.2
        /// compiler gives their metadata.
        fileprivate func machOFileNamingClassesAsSwift4_2() throws -> MachOFile {
            guard self == .guest else { return try machOFile(isStripped: false) }
            return try HostSlice.machOFile(at: CompiledFixtureCopies.copyNamingClassesAsSwift4_2(of: libraryURL(), inModule: Self.client.rawValue))
        }

        fileprivate func loadedImage() throws -> MachOImage {
            // The one linking the others.
            try #require(dlopen(Self.guest.libraryURL().path, RTLD_NOW) != nil, "the images do not load")
            return try #require(MachOImage(name: "lib\(rawValue)"), "\(rawValue) is not loaded")
        }
    }

    /// The graph of `images`, both languages each.
    ///
    /// - Parameter suppliesClasses: Whether the Objective-C table is told of the
    ///   Swift classes without a class object, as the command line does and not
    ///   every host.
    /// - Parameter reversesSuppliedClasses: Whether it is told of them last to
    ///   first. It keeps the first of two classes of one name.
    /// - Parameter isStripped: Whether the files are without their local
    ///   symbols, as a system image is. Not for loaded images.
    /// - Parameter namesClassesAsSwift4_2: Whether the files know the classes of
    ///   another image by the symbols a Swift 4.2 compiler has for them. Neither
    ///   for loaded images nor for stripped ones.
    static func graph(ofClassImages images: [ClassImage] = ClassImage.allCases, readBy reader: Reader, suppliesClasses: Bool, reversesSuppliedClasses: Bool = false, isStripped: Bool = false, namesClassesAsSwift4_2: Bool = false) async throws -> RelationshipGraph {
        var graph = RelationshipGraph()
        for image in images {
            switch reader {
            case .file:
                let machOFile = try namesClassesAsSwift4_2 ? image.machOFileNamingClassesAsSwift4_2() : image.machOFile(isStripped: isStripped)
                try await insertTables(of: machOFile, imagePath: image.path, suppliesClasses: suppliesClasses, reversesSuppliedClasses: reversesSuppliedClasses, into: &graph)
            case .loadedImage: try await insertTables(of: image.loadedImage(), imagePath: image.path, suppliesClasses: suppliesClasses, reversesSuppliedClasses: reversesSuppliedClasses, into: &graph)
            }
        }
        return graph
    }

    private static func insertTables<MachO: MachOSwiftSectionRepresentableWithCache & ObjCMetadataSource>(of machO: MachO, imagePath: String, suppliesClasses: Bool, reversesSuppliedClasses: Bool = false, showsImportedTypes: Bool = false, into graph: inout RelationshipGraph) async throws {
        let suppliedClasses = suppliesClasses ? ObjCSuppliedClass.swiftClassesWithoutClassObjects(in: machO) : []
        try await graph.insert(objcTable(of: machO, imagePath: imagePath, suppliedClasses: reversesSuppliedClasses ? suppliedClasses.reversed() : suppliedClasses))
        try await graph.insert(swiftTable(of: machO, imagePath: imagePath, showsImportedTypes: showsImportedTypes))
    }

    // MARK: - Two Images of One Module

    /// Two images that declare the same types, as the two copies of SwiftUI in
    /// the shared cache do, and one that only refers to them. Each has
    /// subclasses, conformers and refining protocols of its own.
    ///
    /// Read as files and never loaded: the runtime keeps one class of a name.
    enum TwinImage: String, CaseIterable {
        case first = "First"

        case second = "Second"

        /// Declares none of the types both have; compiled and linked against
        /// the second image.
        case referring = "Referring"

        static let moduleName = "RelationshipTwin"

        static let referringModuleName = "RelationshipOther"

        var path: String { "/Fixture/Twin\(rawValue)" }

        fileprivate var swiftSource: String {
            switch self {
            case .first,
                 .second: """
                import CoreGraphics
                import Foundation

                public protocol Marking {}
                public protocol Refining: Marking {}
                open class Panel: NSObject { public override init() { super.init() } }
                open class Root { public init() {} }
                open class Box<Element> { public init() {} }
                public struct Value: Marking {}
                public enum Choice: Marking { case only }

                @objc public protocol Reporting {}

                public protocol \(rawValue)Refining: Refining {}
                public class \(rawValue)Panel: Panel, Refining, Reporting {}
                public class \(rawValue)Root: Root {}
                public class \(rawValue)Box: Box<Int> {}
                public struct \(rawValue)Value: Marking {}

                // C types, which each image has a descriptor of.
                public protocol \(rawValue)Measuring {}
                extension CGPoint: \(rawValue)Measuring {}
                public func pathTypes() -> [Any.Type] { [CGPath.self, CGMutablePath.self] }
                extension CGSize: @retroactive CustomStringConvertible { public var description: String { "" } }
                """
            case .referring: """
                import Foundation
                import \(Self.moduleName)

                public protocol Adding {}
                public protocol GuestRefining: Marking {}
                public class GuestPanel: Panel {}
                public class GuestRoot: Root {}
                public class GuestBox: Box<Int> {}
                public struct GuestValue: Marking {}
                extension Panel: Adding {}
                extension Root: Adding {}
                extension Value: Adding {}
                extension Choice: Adding {}
                """
            }
        }

        fileprivate var objcSource: String {
            let classInterface = """
            #import <Foundation/Foundation.h>
            @protocol RTSharing
            @end
            @interface RTDocument : NSObject
            @end
            @interface RT\(rawValue)Document : RTDocument
            @end
            @implementation RT\(rawValue)Document
            @end

            """
            switch self {
            case .first,
                 .second: return classInterface + """
                @implementation RTDocument
                @end
                """
            case .referring: return classInterface + """
                @interface RTDocument (Sharing) <RTSharing>
                @end
                @implementation RTDocument (Sharing)
                @end
                """
            }
        }

        fileprivate func swiftLibraryURL() throws -> URL {
            // The module of both twins goes by one name, so each has a
            // directory of its own.
            var arguments = ["-swift-version", "5"]
            switch self {
            case .first,
                 .second:
                let modulePath = try #require(Self.moduleDirectories[self]).appendingPathComponent("\(Self.moduleName).swiftmodule").path
                arguments += ["-module-name", Self.moduleName, "-emit-module", "-emit-module-path", modulePath]
            case .referring:
                let twinDirectory = try Self.second.swiftLibraryURL().deletingLastPathComponent().path
                arguments += try ["-module-name", Self.referringModuleName, "-I", #require(Self.moduleDirectories[.second]).path, "-L", twinDirectory, "-lRelationshipTwin\(Self.second.rawValue)"]
            }
            return try FixtureCompiler.shared.dynamicLibrary(named: "RelationshipTwin\(rawValue)", language: .swift, source: swiftSource, arguments: arguments)
        }

        fileprivate func objcLibraryURL() throws -> URL {
            let libraryName = "RelationshipTwinObjC\(rawValue)"
            var arguments = ["-framework", "Foundation"]
            if self == .referring {
                let twinDirectory = try Self.second.objcLibraryURL().deletingLastPathComponent().path
                arguments += ["-L", twinDirectory, "-lRelationshipTwinObjC\(Self.second.rawValue)"]
            }
            return try FixtureCompiler.shared.dynamicLibrary(
                named: libraryName,
                language: .c,
                sourceFiles: [FixtureSourceFile(name: "\(libraryName).m", contents: objcSource)],
                arguments: arguments
            )
        }

        private static let moduleDirectories: [TwinImage: URL] = [
            .first: TypeRelationshipsFixture.makeModuleDirectory(),
            .second: TypeRelationshipsFixture.makeModuleDirectory(),
        ]

        /// A type the image declares.
        func type(_ kind: RelatedType.Kind, _ declaredName: String) -> RelatedType {
            .swift(kind, declaredName, moduleName: self == .referring ? Self.referringModuleName : Self.moduleName, imagePath: path)
        }

        func objcClass(_ runtimeName: String) -> RelatedType {
            RelatedType(kind: .objcClass, name: runtimeName, qualifiedName: runtimeName, imagePath: path)
        }
    }

    /// The graph of the twins written in Swift, both languages each.
    ///
    /// - Parameter showsImportedTypes: Whether an image declares the C types it
    ///   has descriptors of, as the command line and RuntimeViewer have it.
    static func graph(ofTwinImages images: [TwinImage], showsImportedTypes: Bool = false) async throws -> RelationshipGraph {
        var graph = RelationshipGraph()
        for image in images {
            try await insertTables(of: HostSlice.machOFile(at: image.swiftLibraryURL()), imagePath: image.path, suppliesClasses: false, showsImportedTypes: showsImportedTypes, into: &graph)
        }
        return graph
    }

    /// The graph of the twins written in Objective-C.
    static func graph(ofObjCTwinImages images: [TwinImage] = TwinImage.allCases) async throws -> RelationshipGraph {
        var graph = RelationshipGraph()
        for image in images {
            try await graph.insert(objcTable(of: HostSlice.machOFile(at: image.objcLibraryURL()), imagePath: image.path))
        }
        return graph
    }
}
