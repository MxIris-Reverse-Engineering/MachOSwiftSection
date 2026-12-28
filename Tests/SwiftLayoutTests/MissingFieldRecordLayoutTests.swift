import Foundation
import Testing
import MachOKit
import MachOFoundation
import Demangling
@testable import MachOSwiftSection
@testable import SwiftLayout
import SwiftSectionFixtureSupport

/// Types of a library built with `-disable-reflection-metadata`, stored by a
/// library that was not. Their descriptors point at no field records, which reads
/// like a type without fields: a struct of two words was zero bytes, and every
/// field stored behind it was placed too low with nothing to tell.
@Suite
struct MissingFieldRecordLayoutTests {
    private struct Libraries {
        /// Built without reflection metadata; also the first to describe the C types.
        let unrecorded: URL
        /// Declares the generic struct the C types are arguments of, and names none itself.
        let box: URL
        /// Stores the types of the other two.
        let recorded: URL
    }

    private static let libraries = Result {
        let modulesDirectory = FixtureCompiler.shared.productsDirectory.appendingPathComponent("MissingFieldRecordModules")
        try FileManager.default.createDirectory(at: modulesDirectory, withIntermediateDirectories: true)
        // Swift sees the digits alone, not the bit-fields in front of them.
        try """
        typedef struct { unsigned int kind : 8; unsigned int scale : 24; unsigned short digits[8]; } TypedefNumber;
        struct TaggedNumber { unsigned int kind : 8; unsigned int scale : 24; unsigned short digits[8]; };
        """.write(to: modulesDirectory.appendingPathComponent("ImportedNumbers.h"), atomically: true, encoding: .utf8)
        try "module ImportedNumbers { header \"ImportedNumbers.h\" export * }"
            .write(to: modulesDirectory.appendingPathComponent("module.modulemap"), atomically: true, encoding: .utf8)

        func library(named name: String, source: String, arguments: [String] = []) throws -> URL {
            try FixtureCompiler.shared.dynamicLibrary(
                named: name,
                language: .swift,
                source: source,
                arguments: [
                    "-swift-version", "5", "-target", "arm64-apple-macosx15.0", "-I", modulesDirectory.path,
                    "-emit-module", "-emit-module-path", modulesDirectory.appendingPathComponent("\(name).swiftmodule").path,
                ] + arguments
            )
        }

        let unrecorded = try library(
            named: "UnrecordedFixture",
            source: """
            import ImportedNumbers
            public struct Pair { public var first: Int; public var second: Int }
            public struct Marker {}
            public enum Single { case number(Int), nothing }
            public enum Several { case number(Int), text(String), nothing }
            public enum Plain { case one, two }
            @objc public enum Raw: Int { case one, two }
            open class Base { public var first = 0; public var second = 0; public init() {} }
            public func importedTypes() -> [Any.Type] { [TypedefNumber.self, TaggedNumber.self] }
            """,
            arguments: ["-disable-reflection-metadata"]
        )
        let box = try library(named: "BoxFixture", source: "public struct Box<Value> { public var value: Value }")
        let recorded = try library(
            named: "RecordedFixture",
            source: """
            import ObjectiveC
            import ImportedNumbers
            import BoxFixture
            import UnrecordedFixture
            public struct HoldsPair { public var stored: Pair; public var next: Int8 }
            public struct HoldsMarker { public var stored: Marker; public var next: Int8 }
            public struct HoldsSingle { public var stored: Single; public var next: Int8 }
            public struct HoldsSeveral { public var stored: Several; public var next: Int8 }
            public struct HoldsPlain { public var stored: Plain; public var next: Int8 }
            public struct HoldsRaw { public var stored: Raw; public var next: Int8 }
            public struct HoldsTypedefNumber { public var stored: Box<TypedefNumber>; public var next: Int8 }
            public struct HoldsTaggedNumber { public var stored: Box<TaggedNumber>; public var next: Int8 }
            public final class Derived: Base { public var next: Int8 = 0 }
            @_cdecl("recordedFixtureOffsetOfNext") public func offsetOfNext(_ index: Int) -> Int {
                [
                    MemoryLayout<HoldsMarker>.offset(of: \\.next)!,
                    MemoryLayout<HoldsTypedefNumber>.offset(of: \\.next)!,
                    MemoryLayout<HoldsTaggedNumber>.offset(of: \\.next)!,
                    ivar_getOffset(class_getInstanceVariable(Derived.self, "next")!),
                ][index]
            }
            """,
            arguments: [unrecorded, box].flatMap { [$0.path, "-Xlinker", "-rpath", "-Xlinker", $0.deletingLastPathComponent().path] }
        )
        return Libraries(unrecorded: unrecorded, box: box, recorded: recorded)
    }

    private static func machOFile(_ library: KeyPath<Libraries, URL>) throws -> MachOFile {
        try MachOFile(url: libraries.get()[keyPath: library])
    }

    /// `next` where the compiler puts it.
    private static func offsetOfNext(at index: Int) throws -> Int {
        let path = try libraries.get().recorded.path
        let handle = try #require(dlopen(path, RTLD_NOW), "cannot load \(path): \(String(cString: dlerror()))")
        let symbol = try #require(dlsym(handle, "recordedFixtureOffsetOfNext"))
        return unsafeBitCast(symbol, to: (@convention(c) (Int) -> Int).self)(index)
    }

    private static func resolutions(ofFieldsIn typeName: String) throws -> [FieldResolution] {
        let recorded = try machOFile(\.recorded)
        let calculator = try StaticLayoutCalculator(imageUniverse: .dependencyClosure(root: recorded, dependencyImages: [machOFile(\.unrecorded), machOFile(\.box)]))
        return try fieldLayout(ofQualifiedTypeName: "RecordedFixture.\(typeName)", with: calculator, in: recorded).fields.map(\.resolution)
    }

    /// An `@objc` enum is as large as its raw value and any other without
    /// payloads a byte or two; with neither records nor a layout of its own,
    /// nothing in the image tells which of them an enum is.
    @Test(arguments: [("HoldsPair", "Pair"), ("HoldsSingle", "Single"), ("HoldsSeveral", "Several"), ("HoldsPlain", "Plain"), ("HoldsRaw", "Raw")])
    func aFieldBehindATypeWithoutRecordsIsUnknown(typeName: String, storedTypeName: String) throws {
        #expect(try Self.resolutions(ofFieldsIn: typeName) == [
            .unknown(reason: .fieldRecordsUnavailable(qualifiedTypeName: "UnrecordedFixture.\(storedTypeName)")),
            .unknown(reason: .precedingFieldUnresolved),
        ])
    }

    /// The descriptor counts the fields, so none is known to be none.
    @Test func aStructWithoutFieldsTakesNoRoom() throws {
        #expect(try Self.resolutions(ofFieldsIn: "HoldsMarker") == [.computed, .computed])
        try expectNext(in: "HoldsMarker", at: Self.offsetOfNext(at: 0))
    }

    /// The class object tells the size of the instance the fields add up to.
    @Test func aSubclassStartsWhereTheInstanceOfItsSuperclassEnds() throws {
        #expect(try Self.resolutions(ofFieldsIn: "Derived") == [.computed])
        try expectNext(in: "Derived", at: Self.offsetOfNext(at: 3))
    }

    private func expectNext(in typeName: String, at offset: Int) throws {
        let recorded = try Self.machOFile(\.recorded)
        let calculator = try StaticLayoutCalculator(imageUniverse: .dependencyClosure(root: recorded, dependencyImages: [Self.machOFile(\.unrecorded), Self.machOFile(\.box)]))
        let layout = try fieldLayout(ofQualifiedTypeName: "RecordedFixture.\(typeName)", with: calculator, in: recorded)
        #expect(layout.fields.last?.offset == offset)
    }

    /// The library naming the C type as an argument records its layout; the first
    /// one to describe the type does not.
    @Test(arguments: [("HoldsTypedefNumber", 1), ("HoldsTaggedNumber", 2)])
    func aCStructIsLaidOutFromTheRecordOfAnyImage(typeName: String, offsetIndex: Int) throws {
        let box = try Self.machOFile(\.box)
        let calculator = try StaticLayoutCalculator(imageUniverse: .dependencyClosure(root: box, dependencyImages: [Self.machOFile(\.unrecorded), Self.machOFile(\.recorded)]))
        let holder = try calculator.resolver.layout(
            forTypeNode: demangleAsNode("15RecordedFixture\(typeName.count)\(typeName)V", isType: true),
            in: calculator.imageUniverse.rootImage
        )
        // `next` is the last field, and one byte.
        #expect(try holder.size == Self.offsetOfNext(at: offsetIndex) + 1)
    }

    /// Of a C type no image records, not even the size is known.
    @Test(arguments: ["TypedefNumber", "TaggedNumber"])
    func aCStructNoImageRecordsIsUnknown(typeName: String) throws {
        let unrecorded = try Self.machOFile(\.unrecorded)
        #expect(throws: LayoutResolutionError.self) {
            try fieldLayout(ofQualifiedTypeName: "__C.\(typeName)", with: StaticLayoutCalculator(machO: unrecorded), in: unrecorded)
        }
        let calculator = try StaticLayoutCalculator(machO: unrecorded)
        let mangledTypeName = typeName == "TypedefNumber" ? "So13TypedefNumbera" : "So12TaggedNumberV"
        #expect(throws: LayoutResolutionError.self) {
            try calculator.resolver.layout(forTypeNode: demangleAsNode(mangledTypeName, isType: true), in: calculator.imageUniverse.rootImage)
        }
    }
}
