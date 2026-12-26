import Foundation
import Testing
import MachOKit
import MachOFoundation
@testable import MachOSwiftSection
import MachOObjCSection
import SwiftSectionFixtureSupport
@testable import SwiftSectionTestingSupport
@_spi(Internals) @testable import SwiftObjCInterop

/// `SwiftClassObjectIndex.runtimeNamesByClassDescriptorOffset(in:)`: the
/// Objective-C runtime name of every non-generic Swift class in the class
/// list, by the class's nominal type descriptor.
enum SwiftClassRuntimeNames {
    /// The image's classes in descriptor order, each with its runtime name: a
    /// form two readers' answers compare in, since their offsets differ.
    struct NamedClass: Equatable {
        let name: String
        let isGeneric: Bool
        let runtimeName: String?
    }

    static func namedClasses(in machO: some MachOSwiftSectionRepresentableWithCache) throws -> [NamedClass] {
        let runtimeNames = SwiftClassObjectIndex.shared.runtimeNamesByClassDescriptorOffset(in: machO)
        var namedClasses: [NamedClass] = []
        for case .class(let classDescriptor) in try machO.swift.typeContextDescriptors {
            namedClasses.append(
                NamedClass(
                    name: try classDescriptor.name(in: machO.context),
                    isGeneric: classDescriptor.layout.flags.isGeneric,
                    runtimeName: runtimeNames[classDescriptor.offset]
                )
            )
        }
        #expect(namedClasses.count { $0.runtimeName != nil } == runtimeNames.count, "every entry is a class the image declares")
        return namedClasses
    }
}

@Suite(.serialized, ExclusiveImageAccess(RenamedObjCClassFixture.moduleName))
struct RenamedSwiftClassRuntimeNameTests {
    private static func expectRuntimeNames(in machO: some MachOSwiftSectionRepresentableWithCache) throws {
        let namedClasses = try SwiftClassRuntimeNames.namedClasses(in: machO)
        func runtimeNames(ofClassNamed name: String) -> [String?] {
            namedClasses.filter { $0.name == name }.map(\.runtimeName)
        }

        // Renamed by the source, on both object models.
        #expect(runtimeNames(ofClassNamed: "RenamedWidget") == ["RCFRenamedWidget"])
        #expect(runtimeNames(ofClassNamed: "RCFSameNameWidget") == ["RCFSameNameWidget"])
        #expect(runtimeNames(ofClassNamed: "NestedWidget") == ["RCFNestedWidget"])
        #expect(runtimeNames(ofClassNamed: "NativeRoot") == ["RCFNativeRoot"])
        #expect(runtimeNames(ofClassNamed: "RenamedActor") == ["RCFRenamedActor"])
        // Not renamed: the mangling.
        #expect(runtimeNames(ofClassNamed: "PlainWidget") == ["_TtC23RenamedObjCClassFixture11PlainWidget"])
        #expect(runtimeNames(ofClassNamed: "PlainDrifter") == ["_TtC23RenamedObjCClassFixture12PlainDrifter"])
        // A resilient superclass keeps the class out of the class list.
        #expect(runtimeNames(ofClassNamed: "ResilientChild") == [nil])

        // Two private classes of one name, told apart by their descriptors.
        let twinNames = runtimeNames(ofClassNamed: "PrivateTwin").compactMap(\.self)
        #expect(twinNames.count == 2)
        #expect(twinNames.contains("RCFPrivateTwin"))
        #expect(twinNames.contains { $0.hasPrefix("_TtC23RenamedObjCClassFixtureP33_") && $0.hasSuffix("11PrivateTwin") })
    }

    @Test func runtimeNamesAreReadFromTheFile() throws {
        try Self.expectRuntimeNames(in: try RenamedObjCClassFixture.machOFile(.full))
    }

    @Test func runtimeNamesAreReadInProcess() throws {
        try Self.expectRuntimeNames(in: try RenamedObjCClassFixture.loadedImage())
    }

    @Test func bothReadersAnswerTheSame() throws {
        let namedClassesOfFile = try SwiftClassRuntimeNames.namedClasses(in: try RenamedObjCClassFixture.machOFile(.full))
        let namedClassesOfImage = try SwiftClassRuntimeNames.namedClasses(in: try RenamedObjCClassFixture.loadedImage())
        #expect(namedClassesOfFile == namedClassesOfImage)
    }
}

/// Over the shared fixture, whose classes take every metadata strategy.
@Suite
final class SwiftFixtureClassRuntimeNameTests: MachOSwiftSectionFixtureTests, @unchecked Sendable {
    /// A class either has a class object or is one the image keeps none for,
    /// which another index lists from the descriptors: a generic class, one
    /// with a resilient superclass and one with generic ancestry.
    private func expectEveryClassWithAClassObject(in machO: some MachOSwiftSectionRepresentableWithCache) throws {
        let runtimeNames = SwiftClassObjectIndex.shared.runtimeNamesByClassDescriptorOffset(in: machO)
        let offsetsWithoutClassObject = Set(SwiftClassWithoutClassObjectIndex.shared.classes(in: machO).map(\.descriptorOffset))
        var classDescriptorOffsets: Set<Int> = []
        for case .class(let classDescriptor) in try machO.swift.typeContextDescriptors {
            classDescriptorOffsets.insert(classDescriptor.offset)
        }
        try #require(!offsetsWithoutClassObject.isEmpty)
        #expect(Set(runtimeNames.keys) == classDescriptorOffsets.subtracting(offsetsWithoutClassObject))
    }

    @MainActor
    @Test func everyClassWithAClassObjectIsNamed() throws {
        try expectEveryClassWithAClassObject(in: machOFile)
        try expectEveryClassWithAClassObject(in: machOImage)
    }

    @MainActor
    @Test func genericClassesAreNotNamed() throws {
        let genericClasses = try SwiftClassRuntimeNames.namedClasses(in: machOFile).filter(\.isGeneric)
        try #require(!genericClasses.isEmpty)
        #expect(genericClasses.allSatisfy { $0.runtimeName == nil })
    }

    @MainActor
    @Test func bothReadersAnswerTheSame() throws {
        #expect(try SwiftClassRuntimeNames.namedClasses(in: machOFile) == SwiftClassRuntimeNames.namedClasses(in: machOImage))
    }
}

/// Images of a precise shape, compiled here.
@Suite
struct CompiledSwiftClassRuntimeNameTests {
    private static let source = """
    import Foundation
    public class Box<Element> {
        public var element: Element
        public init(element: Element) { self.element = element }
    }
    @objc(CompiledRenamedWidget) public class Widget: NSObject {}
    public class PlainRoot {}
    @inline(never) public func boxOfIntegerMetadata() -> Any.Type { Box<Int>.self }
    """

    /// The compiler emits `Box<Int>`'s metadata as a constant, a class object
    /// in shape, whose descriptor is `Box`'s.
    @Test func aPrespecializedGenericClassIsNotNamed() throws {
        let libraryURL = try FixtureCompiler.shared.dynamicLibrary(
            named: "PrespecializedClassRuntimeNameFixture",
            language: .swift,
            source: Self.source,
            arguments: ["-O", "-target", "arm64-apple-macosx15.0", "-Xfrontend", "-prespecialize-generic-metadata"]
        )
        let machOFile = try HostSlice.machOFile(at: libraryURL)
        try #require(machOFile.symbols.contains { $0.name == "_$s37PrespecializedClassRuntimeNameFixture3BoxCySiGMf" }, "Box<Int> is not prespecialized")

        let namedClasses = try SwiftClassRuntimeNames.namedClasses(in: machOFile)
        #expect(namedClasses.first { $0.name == "Box" }?.runtimeName == nil)
        #expect(namedClasses.first { $0.name == "Widget" }?.runtimeName == "CompiledRenamedWidget")
        #expect(namedClasses.first { $0.name == "PlainRoot" }?.runtimeName == "_TtC37PrespecializedClassRuntimeNameFixture9PlainRoot")
    }

    /// A class object in the class list whose descriptor is generic names an
    /// instantiation, not the generic class. This compiler lists none, so a
    /// copy of the library marks `Widget`'s descriptor as generic.
    @Test func aListedClassObjectWithAGenericDescriptorIsNotNamed() throws {
        let libraryURL = try FixtureCompiler.shared.dynamicLibrary(named: "ListedGenericClassFixture", language: .swift, source: Self.source)
        let patchedLibraryURL = try CompiledFixtureCopies.patchedCopy(of: libraryURL) { bytes, machOFile in
            for case .class(let classDescriptor) in try machOFile.swift.typeContextDescriptors where try classDescriptor.name(in: machOFile.context) == "Widget" {
                bytes[classDescriptor.offset] |= UInt8(ContextDescriptorFlags.isGeneric.rawValue)
            }
        }
        defer { try? FileManager.default.removeItem(at: patchedLibraryURL.deletingLastPathComponent()) }

        let namedClasses = try SwiftClassRuntimeNames.namedClasses(in: try HostSlice.machOFile(at: patchedLibraryURL))
        let widget = try #require(namedClasses.first { $0.name == "Widget" })
        try #require(widget.isGeneric)
        #expect(widget.runtimeName == nil)
        #expect(namedClasses.first { $0.name == "PlainRoot" }?.runtimeName == "_TtC25ListedGenericClassFixture9PlainRoot")
    }

    /// Built for a system older than the stable Swift ABI, a class object
    /// carries the pre-stable mark until the runtime loads it.
    @Test func aClassBuiltForASystemBeforeTheStableABIIsNamed() throws {
        let libraryURL = try FixtureCompiler.shared.dynamicLibrary(
            named: "BackDeployedClassRuntimeNameFixture",
            language: .swift,
            source: Self.source,
            arguments: ["-target", "x86_64-apple-macosx10.13"]
        )
        let machOFile = try HostSlice.machOFile(at: libraryURL)
        let classObjects = machOFile.objcImplementationClassObjects() ?? []
        try #require(!classObjects.isEmpty && classObjects.allSatisfy { $0.isSwift && !$0.isSwiftStable })

        let namedClasses = try SwiftClassRuntimeNames.namedClasses(in: machOFile)
        #expect(namedClasses.first { $0.name == "Widget" }?.runtimeName == "CompiledRenamedWidget")
        #expect(namedClasses.first { $0.name == "PlainRoot" }?.runtimeName == "_TtC35BackDeployedClassRuntimeNameFixture9PlainRoot")
    }

    /// The renamed classes are asked for on demand by other indexes, which
    /// must not pay for naming every class — nor the other way round.
    @Test func eachTableIsBuiltOnItsOwn() throws {
        func machOFile(named name: String) throws -> MachOFile {
            try HostSlice.machOFile(at: FixtureCompiler.shared.dynamicLibrary(named: name, language: .swift, source: Self.source))
        }

        let askedForRenamedClasses = try machOFile(named: "RenamedClassesOnlyFixture")
        try #require(SwiftClassObjectIndex.shared.customObjCClassName(forClassDescriptorOffset: 0, in: askedForRenamedClasses) == nil)
        #expect(SwiftClassObjectIndex.shared.contains(in: askedForRenamedClasses))
        #expect(!SwiftClassObjectIndex.shared.containsRuntimeNames(in: askedForRenamedClasses))

        let askedForRuntimeNames = try machOFile(named: "RuntimeNamesOnlyFixture")
        try #require(!SwiftClassObjectIndex.shared.runtimeNamesByClassDescriptorOffset(in: askedForRuntimeNames).isEmpty)
        #expect(SwiftClassObjectIndex.shared.containsRuntimeNames(in: askedForRuntimeNames))
        #expect(!SwiftClassObjectIndex.shared.contains(in: askedForRuntimeNames))
    }
}
