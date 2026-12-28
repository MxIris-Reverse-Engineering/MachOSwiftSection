import Foundation
import MachODependencies
import MachOFoundation
import MachOKit
import SwiftSectionFixtureSupport
import Testing
@testable import TypeRelationships

/// `RelatedType.declaringImage(among:)`, over the running system's dyld shared
/// cache: which image declares a type is read off the export tries.
@Suite(.enabled(if: FullDyldCache.cachedHost != nil, "needs the host's dyld shared cache"))
struct DeclaringImageTests {
    private static func cache() throws -> FullDyldCache { try #require(FullDyldCache.cachedHost) }

    private static let nsObject = RelatedType(kind: .objcClass, name: "NSObject", qualifiedName: "NSObject", imagePath: nil)
    private static let view = RelatedType(kind: .swiftProtocol, name: "7SwiftUI4ViewP", qualifiedName: "SwiftUI.View", imagePath: nil)
    private static let layer = RelatedType(kind: .objcClass, name: "CALayer", qualifiedName: "CALayer", imagePath: nil)

    @Test("NSObject, seen from what AppKit links")
    func amongDependencies() throws {
        let appKit = try #require(try Self.cache().mainCache.machOFile(by: .name("AppKit")))
        let closure = DependencyClosure(root: appKit, searchPaths: [.systemDyldSharedCache], traversal: .transitive)
        let declaringImage = try #require(Self.nsObject.declaringImage(among: closure.images))
        #expect(declaringImage.imagePath == "/usr/lib/libobjc.A.dylib")
    }

    /// The whole cache, as a host without an index would ask.
    @Test("a type is found among every image of the cache", arguments: [
        (nsObject, "/usr/lib/libobjc.A.dylib"),
        (view, "/System/Library/Frameworks/SwiftUICore.framework/Versions/A/SwiftUICore"),
        (layer, "/System/Library/Frameworks/QuartzCore.framework/Versions/A/QuartzCore"),
    ])
    func amongEveryImage(type: RelatedType, imagePath: String) throws {
        let cache = try Self.cache()
        let clock = ContinuousClock()
        var declaringImage: MachOFile?
        let duration = clock.measure { declaringImage = type.declaringImage(among: cache.machOFiles()) }
        print("\(type.qualifiedName): \(declaringImage?.imagePath ?? "none") in \(duration)")
        #expect(declaringImage?.imagePath == imagePath)
    }

    /// Foundation re-exports the URL loading classes, which CFNetwork declares.
    @Test("an image that only re-exports the declaration is not the answer")
    func reexportsDoNotCount() throws {
        let foundation = try #require(try Self.cache().mainCache.machOFile(by: .name("Foundation")))
        let type = RelatedType(kind: .objcClass, name: "NSCachedURLResponse", qualifiedName: "NSCachedURLResponse", imagePath: nil)
        let symbolName = try #require(type.exportedDeclarationSymbolName)
        try #require(foundation.exportTrie?.search(by: symbolName) != nil, "Foundation no longer re-exports \(type.name)")
        #expect(type.declaringImage(among: [foundation]) == nil)
        #expect(type.declaringImage(among: try Self.cache().machOFiles())?.imagePath.hasSuffix("/CFNetwork") == true)
    }

    @Test("an Objective-C protocol and a type nobody exports have no answer")
    func typesWithoutASymbol() throws {
        let libobjc = try #require(try Self.cache().mainCache.machOFile(by: .name("libobjc.A")))
        #expect(RelatedType(kind: .objcProtocol, name: "NSObject", qualifiedName: "NSObject", imagePath: nil).declaringImage(among: [libobjc]) == nil)
        #expect(RelatedType(kind: .objcClass, name: "NoSuchClass", qualifiedName: "NoSuchClass", imagePath: nil).declaringImage(among: [libobjc]) == nil)
        #expect(Self.nsObject.declaringImage(among: []) == nil)
    }
}
