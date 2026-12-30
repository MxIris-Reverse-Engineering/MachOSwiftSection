#if os(macOS)

import Foundation
import SwiftSectionFixtureSupport
@testable import SwiftSectionKit
import Testing

private typealias Assembly = Swift4_2Assembly

/// What is printed of a member of a Swift 4.2 class that has no slot in the
/// class's method table. The metadata of the time does not list overrides, so
/// such a member is `final` or an override, and only a class without a
/// superclass tells which (evolution proposal `legacy-swift-metadata`).
@Suite
struct LegacyClassMemberRequestTests {
    private static let instanceMethod = 0x10
    private static let instanceGetter = 0x12

    /// Functions called `symbols`, for the implementations of members.
    private static func functions(_ symbols: [String]) -> String {
        symbols.enumerated().map { index, symbol in
            """

            void legacy_fixture_member_\(index)(void) __asm__("_\(symbol)");
            void legacy_fixture_member_\(index)(void) {}
            """
        }.joined()
    }

    /// The module `Drawing`:
    ///
    ///     class Canvas { final var width: Int; var height: Int; func draw(); final func clear() }
    ///     class Layer: Canvas { var opacity: Int; func hide(); override func draw() }
    ///     class Sprite: Other.Base { func spin(); override func draw() }
    ///     final class Marker { var weight: Int; func erase() }
    ///
    /// `Other.Base` is resilient here. `Marker` has no method table.
    private static var drawing: LegacyMetadataFixture {
        var fixture = LegacyMetadataFixture(
            swift4_2Library: "ClassMembers",
            types: ["Canvas", "Layer", "Sprite", "Marker"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.class("Canvas", name: "Canvas", parent: "Module", fieldCount: 2, methods: [
                    .init(flags: instanceMethod, implementation: "$S7Drawing6CanvasC4drawyyF"),
                    .init(flags: instanceGetter, implementation: "$S7Drawing6CanvasC6heightSivg"),
                ]),
                Assembly.class("Layer", name: "Layer", parent: "Module", superclass: .init(kind: 0, symbol: "Canvas"), fieldCount: 1, methods: [
                    .init(flags: instanceMethod, implementation: "$S7Drawing5LayerC4hideyyF"),
                ]),
                Assembly.class("Sprite", name: "Sprite", parent: "Module", superclass: .init(kind: 1, symbol: "Base_slot"), resilientBounds: "Sprite_bounds", methods: [
                    .init(flags: instanceMethod, implementation: "$S7Drawing6SpriteC4spinyyF"),
                ]),
                Assembly.class("Marker", name: "Marker", parent: "Module", fieldCount: 1),
            ],
            names: ["Canvas", "Layer", "Marker"].map { Assembly.symbolicName("\($0)_type", context: $0) } + [
                Assembly.string("Int_type", "Si"),
                Assembly.fieldNames("width", "height", "opacity", "weight"),
            ],
            fields: [
                Assembly.fieldDescriptor("Canvas_fields", typeName: "Canvas_type", kind: 1, fields: [
                    .init(name: "width", typeName: "Int_type", isVariable: true),
                    .init(name: "height", typeName: "Int_type", isVariable: true),
                ]),
                Assembly.fieldDescriptor("Layer_fields", typeName: "Layer_type", superclassName: "Canvas_type", kind: 1, fields: [
                    .init(name: "opacity", typeName: "Int_type", isVariable: true),
                ]),
                Assembly.fieldDescriptor("Marker_fields", typeName: "Marker_type", kind: 1, fields: [
                    .init(name: "weight", typeName: "Int_type", isVariable: true),
                ]),
            ],
            data: [
                Assembly.slot("Base_slot", target: "$S5Other4BaseCMn"),
                "\"_Sprite_bounds\":\n.quad 0\n.long 0\n.long 0",
            ],
            undefinedSymbols: ["$S5Other4BaseCMn"]
        )
        fixture.declarations += functions([
            "$S7Drawing6CanvasC4drawyyF",
            "$S7Drawing6CanvasC5clearyyF",
            "$S7Drawing6CanvasC5widthSivg",
            "$S7Drawing6CanvasC6heightSivg",
            "$S7Drawing5LayerC4hideyyF",
            "$S7Drawing5LayerC4drawyyF",
            "$S7Drawing5LayerC7opacitySivg",
            "$S7Drawing6SpriteC4spinyyF",
            "$S7Drawing6SpriteC4drawyyF",
            "$S7Drawing6MarkerC5eraseyyF",
            "$S7Drawing6MarkerC6weightSivg",
        ])
        return fixture
    }

    private static func interface(ofFileAt path: String) async throws -> String {
        let output = RecordingOutput()
        try await InterfaceRequest(source: .file(path: path, architecture: nil)).run(output: output, environment: .testing)
        return output.printedProduct
    }

    private static func dump(ofFileAt path: String) async throws -> String {
        let output = RecordingOutput()
        try await DumpRequest(source: .file(path: path, architecture: nil)).run(output: output, environment: .testing)
        return output.printedProduct
    }

    /// The lines of the class `name` of `Drawing`, from its header to its end.
    /// Its name is qualified in a dump, and not in an interface.
    private static func lines(ofClass name: String, in text: String) throws -> [String] {
        let lines = text.split(separator: "\n").map(String.init)
        let start = lines.firstIndex { line in
            !line.hasPrefix("//") && ["class \(name)", "class Drawing.\(name)"].contains { line.contains($0) }
        }
        let firstLine = try #require(start, "no class \(name) in:\n\(text)")
        return Array(lines[firstLine...].prefix { $0 != "}" })
    }

    private static func line(declaring member: String, in lines: [String]) throws -> String {
        try #require(lines.first { $0.contains(member) }, "no \(member) in:\n\(lines.joined(separator: "\n"))")
    }

    // MARK: - Classes with a superclass

    @Test("A member without a slot is neither final nor an override in a class with a superclass, in this image or another", arguments: [
        ("Layer", ["func hide()", "func draw()", "var opacity: Swift.Int"]),
        ("Sprite", ["func spin()", "func draw()"]),
    ])
    func membersOfSubclasses(className: String, members: [String]) async throws {
        let interface = try await Self.interface(ofFileAt: Self.drawing.libraryURL().path)
        let lines = try Self.lines(ofClass: className, in: interface)
        for member in members {
            let line = try Self.line(declaring: member, in: lines)
            #expect(!line.contains("final"), "\(line)")
            #expect(!line.contains("override"), "\(line)")
        }
    }

    @Test("The dump does not call a property of such a class final either")
    func dumpedPropertyOfSubclass() async throws {
        let lines = try await Self.lines(ofClass: "Layer", in: Self.dump(ofFileAt: Self.drawing.libraryURL().path))
        let line = try Self.line(declaring: "var opacity: Swift.Int", in: lines)
        #expect(!line.contains("final"), "\(line)")
    }

    // MARK: - Classes without one

    @Test("A member without a slot is final in a class without a superclass")
    func membersOfRootClass() async throws {
        let path = try Self.drawing.libraryURL().path
        let interfaceLines = try await Self.lines(ofClass: "Canvas", in: Self.interface(ofFileAt: path))
        for member in ["final func clear()", "final var width: Swift.Int"] {
            _ = try Self.line(declaring: member, in: interfaceLines)
        }
        for member in ["func draw()", "var height: Swift.Int"] {
            let line = try Self.line(declaring: member, in: interfaceLines)
            #expect(!line.contains("final"), "\(line)")
        }

        let dumpLines = try await Self.lines(ofClass: "Canvas", in: Self.dump(ofFileAt: path))
        _ = try Self.line(declaring: "final var width: Swift.Int", in: dumpLines)
        let line = try Self.line(declaring: "var height: Swift.Int", in: dumpLines)
        #expect(!line.contains("final"), "\(line)")
    }

    @Test("No member of a class without a method table is final")
    func membersOfClassWithoutMethodTable() async throws {
        let path = try Self.drawing.libraryURL().path
        let interfaceLines = try await Self.lines(ofClass: "Marker", in: Self.interface(ofFileAt: path))
        for member in ["func erase()", "var weight: Swift.Int"] {
            let line = try Self.line(declaring: member, in: interfaceLines)
            #expect(!line.contains("final"), "\(line)")
        }
        let dumpLines = try await Self.lines(ofClass: "Marker", in: Self.dump(ofFileAt: path))
        let line = try Self.line(declaring: "var weight: Swift.Int", in: dumpLines)
        #expect(!line.contains("final"), "\(line)")
    }

    // MARK: - Overrides of Objective-C methods

    /// A class as the Objective-C runtime reads it, with one method. A
    /// `descriptor` makes it one of Swift.
    private static func objectiveCClass(_ symbol: String, runtimeName: String, superclass: String?, descriptor: String?, selector: String, implementation: String) -> String {
        func pointer(to symbol: String?) -> String {
            symbol.map { ".quad \"_\($0)\"" } ?? ".quad 0"
        }
        let swiftClassFlag = descriptor == nil ? 0 : 1
        let rootClassFlag = superclass == nil ? 2 : 0
        return """
        .p2align 3
        "_\(symbol)":
        .quad 0
        \(pointer(to: superclass))
        .quad 0
        .quad 0
        .quad "_\(symbol)_data" + \(swiftClassFlag)
        .space 24
        \(pointer(to: descriptor))
        .quad 0
        "_\(symbol)_data":
        .long \(rootClassFlag)
        .space 20
        .quad "_\(symbol)_name"
        .quad "_\(symbol)_methods"
        .space 32
        "_\(symbol)_methods":
        .long 24
        .long 1
        .quad "_\(symbol)_selector"
        .quad "_\(symbol)_method_types"
        .quad "_\(implementation)"
        "_\(symbol)_name":
        .asciz "\(runtimeName)"
        "_\(symbol)_selector":
        .asciz "\(selector)"
        "_\(symbol)_method_types":
        .asciz "v16@0:8"
        .p2align 3
        """
    }

    /// `class Panel: LegacyBase`, whose superclass is one of Objective-C and
    /// has the method `refresh`.
    private static func panelLibraryURL() throws -> URL {
        // The linker takes a class list in `__DATA` apart. It gets to see this
        // one under another segment's name.
        let hiddenSegment = "__LEGACY"
        var fixture = LegacyMetadataFixture(
            swift4_2Library: "ObjectiveCOverride",
            types: ["Panel"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.class("Panel", name: "Panel", parent: "Module", superclass: .init(kind: 3, symbol: "LegacyBase_slot"), methods: [
                    .init(flags: instanceMethod, implementation: "$S7Drawing5PanelC4hideyyF"),
                ]),
            ],
            data: [
                objectiveCClass("LegacyBase_class", runtimeName: "LegacyBase", superclass: nil, descriptor: nil, selector: "refresh", implementation: "legacy_fixture_function"),
                objectiveCClass("Panel_class", runtimeName: "_TtC7Drawing5Panel", superclass: "LegacyBase_class", descriptor: "Panel", selector: "refresh", implementation: "$S7Drawing5PanelC7refreshyyFTo"),
                Assembly.slot("LegacyBase_slot", target: "LegacyBase_class"),
            ]
        )
        fixture.sections.append(.init("\(hiddenSegment),__objc_classlist", [
            Assembly.slot("LegacyBase_list_entry", target: "LegacyBase_class"),
            Assembly.slot("Panel_list_entry", target: "Panel_class"),
        ].joined(separator: "\n")))
        fixture.declarations += functions([
            "$S7Drawing5PanelC4hideyyF",
            "$S7Drawing5PanelC7refreshyyF",
            "$S7Drawing5PanelC7refreshyyFTo",
            "$S7Drawing5PanelC5closeyyF",
        ])
        return try CompiledFixtureCopies.patchedCopy(of: fixture.libraryURL()) { bytes, _ in
            func segmentNameField(_ name: String) -> Data {
                Data(name.utf8) + Data(count: 16 - name.utf8.count)
            }
            let hiddenName = segmentNameField(hiddenSegment)
            let readableName = segmentNameField("__DATA_DIRTY")
            // The segment's own name, and its section's.
            var searchRange = bytes.startIndex ..< bytes.endIndex
            while let range = bytes.range(of: hiddenName, in: searchRange) {
                bytes.replaceSubrange(range, with: readableName)
                searchRange = range.upperBound ..< bytes.endIndex
            }
        }
    }

    @Test("An override of an Objective-C method is still told by the method table of the Objective-C runtime")
    func overrideOfObjectiveCMethod() async throws {
        let interface = try await Self.interface(ofFileAt: Self.panelLibraryURL().path)
        let lines = try Self.lines(ofClass: "Panel", in: interface)
        let overridingLine = try Self.line(declaring: "func refresh()", in: lines)
        #expect(overridingLine.contains("@objc") && overridingLine.contains("override func refresh()"), "\(overridingLine)")
        // Nothing says what this one is.
        let line = try Self.line(declaring: "func close()", in: lines)
        #expect(!line.contains("final"), "\(line)")
        #expect(!line.contains("override"), "\(line)")
    }
}

#endif
