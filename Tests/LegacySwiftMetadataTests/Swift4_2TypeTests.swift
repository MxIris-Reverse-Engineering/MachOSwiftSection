import Demangling
import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
@_spi(Internals) import SwiftInspection
import SwiftSectionFixtureSupport
import Testing

private typealias Assembly = Swift4_2Assembly

@Suite
struct Swift4_2TypeTests {
    // MARK: - Names, parents and fields

    @Test("Structs, enums and classes have their names, their parents and their fields")
    func typesAndFields() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "TypesAndFields",
            types: ["Point", "Shape", "Shape_Style", "Canvas"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Point", name: "Point", parent: "Module", fieldCount: 2),
                Assembly.enumeration("Shape", name: "Shape", parent: "Module", payloadCaseCount: 1, emptyCaseCount: 1),
                Assembly.structure("Shape_Style", name: "Style", parent: "Shape"),
                Assembly.class("Canvas", name: "Canvas", parent: "Module", fieldCount: 2),
            ],
            names: [
                Assembly.symbolicName("Point_type", context: "Point"),
                Assembly.symbolicName("Shape_type", context: "Shape"),
                Assembly.symbolicName("Canvas_type", context: "Canvas"),
                Assembly.string("Int_type", "Si"),
                Assembly.string("Text_type", "SSSg"),
                Assembly.fieldNames("x", "label", "marker", "empty", "origin", "target"),
            ],
            fields: [
                Assembly.fieldDescriptor("Point_fields", typeName: "Point_type", fields: [
                    .init(name: "x", typeName: "Int_type"),
                    .init(name: "label", typeName: "Text_type", isVariable: true),
                ]),
                Assembly.fieldDescriptor("Shape_fields", typeName: "Shape_type", kind: 2, fields: [
                    .init(name: "marker", typeName: "Point_type"),
                    .init(name: "empty", typeName: nil),
                ]),
                // Both fields share the one name, which is moved once.
                Assembly.fieldDescriptor("Canvas_fields", typeName: "Canvas_type", kind: 1, fields: [
                    .init(name: "origin", typeName: "Point_type"),
                    .init(name: "target", typeName: "Point_type", isVariable: true),
                ]),
            ]
        ))

        #expect(try library.typeNames == ["Drawing.Point", "Drawing.Shape", "Drawing.Shape.Style", "Drawing.Canvas"])
        #expect(try library.fields(of: library.type(named: "Drawing.Point")) == ["let x: Swift.Int", "var label: Swift.Optional<Swift.String>"])
        #expect(try library.fields(of: library.type(named: "Drawing.Shape")) == ["let marker: Drawing.Point", "let empty"])
        #expect(try library.fields(of: library.type(named: "Drawing.Canvas")) == ["let origin: Drawing.Point", "var target: Drawing.Point"])
        // The compiler wrote no fields for it, which it does not say it has.
        #expect(try library.fields(of: library.type(named: "Drawing.Shape.Style")).isEmpty)

        guard case .enum(let shape) = try library.type(named: "Drawing.Shape") else { Issue.record("no enum"); return }
        #expect(shape.descriptor.numberOfPayloadCases == 1)
        #expect(shape.descriptor.numberOfEmptyCases == 1)
        guard case .struct(let point) = try library.type(named: "Drawing.Point") else { Issue.record("no struct"); return }
        #expect(point.descriptor.numFields == 2)
        #expect(point.descriptor.isUnique)

        #expect(library.source.skippedRecords.isEmpty)
        #expect(library.source.unrecordedFacts == .everySwift4_2File)
        let sectionNames = library.machOFile.sections64.map(\.sectionName)
        #expect(sectionNames.contains("__swift5_fieldmd"))
        #expect(!sectionNames.contains("__swift4_typeref"))
    }

    @Test("A type whose fields the compiler did not write says so")
    func missingFields() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "MissingFields",
            types: ["Vector"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Vector", name: "Vector", parent: "Module", fieldCount: 2),
            ]
        ))
        #expect(try library.fields(of: library.type(named: "Drawing.Vector")).isEmpty)
        #expect(library.source.unrecordedFacts == [.everySwift4_2File, .fieldTypes])
    }

    /// Not open to reflection are an `@objc` enum, and a struct with an
    /// alignment of its own, as those of `simd` are: Swift 4.0 has the name of
    /// its property, which would look removed.
    @Test("A type without a field descriptor is missing its properties, or its cases if it is open to reflection", arguments: [
        (18, [0, 4], 0, false),
        (18, [0, 4], 4, true),
        (18, [1, 0], 4, true),
        // Only the offset of the payload's size, and no case.
        (18, [0x0300_0000, 0], 4, false),
        (17, [1, 2], 0, true),
        (17, [1, 2], 4, true),
        (17, [0, 2], 4, false),
    ] as [(Int, [Int], Int, Bool)])
    func typesWithoutFieldDescriptor(kind: Int, layout: [Int], kindFlags: Int, isMissingFields: Bool) throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "TypesWithoutFieldDescriptor",
            types: ["Match"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.type("Match", kind: kind, name: "Match", parent: "Module", kindFlags: kindFlags, layout: layout.map { ".long \($0)" }),
            ]
        ))
        #expect(try library.typeNames == ["Drawing.Match"])
        #expect(library.source.unrecordedFacts == (isMissingFields ? [.everySwift4_2File, .fieldTypes] : .everySwift4_2File))
        #expect(library.source.skippedRecords.isEmpty)
    }

    @Test("Types in extensions and in anonymous contexts keep what they are declared in")
    func typesInOtherContexts() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "TypesInOtherContexts",
            types: ["Token", "Cursor", "Secret"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.extensionContext("String_extension", module: "Module", extendedTypeName: "String_type"),
                Assembly.structure("Token", name: "Token", parent: "String_extension"),
                Assembly.extensionContext("Array_extension", module: "Module", extendedTypeName: "Array_type", genericSignature: .init(parameterCount: 1)),
                Assembly.structure("Cursor", name: "Cursor", parent: "Array_extension", genericSignature: .init(parameterCount: 1)),
                Assembly.anonymousContext("Anonymous", parent: "Module"),
                Assembly.structure("Secret", name: "Secret", parent: "Anonymous"),
            ],
            names: [
                Assembly.string("String_type", "SS"),
                Assembly.string("Array_type", "SayxG"),
            ]
        ))

        #expect(try library.typeNames == [
            "(extension in Drawing):Swift.String.Token",
            "(extension in Drawing):Swift.Array.Cursor",
            library.positionName(of: "Secret", in: "Drawing", anonymousContext: "Anonymous"),
        ])
        let arrayExtension = try #require(try library.parent(of: library.types[1]).extensionContextDescriptor)
        #expect(try arrayExtension.genericContext(in: library.context)?.parameters.count == 1)
        // What is around it is not in the file (see Swift4_2PrivateTypeTests).
        let anonymousContext = try #require(try library.parent(of: library.types[2]).anonymousContextDescriptor)
        let outerContext = try #require(try anonymousContext.parent(in: library.context)?.resolved?.anonymousContextDescriptor)
        #expect(try outerContext.parent(in: library.context)?.resolved?.moduleContextDescriptor?.name(in: library.context) == "Drawing")
        #expect(library.source.skippedRecords.isEmpty)
    }

    // MARK: - Classes

    private static func superclassFixture() -> LegacyMetadataFixture {
        LegacyMetadataFixture(
            swift4_2Library: "Superclasses",
            types: ["Base", "Generic", "Derived", "Specialized", "Foreign", "ObjectiveC", "Unreflected", "UnreflectedForeign", "UnreflectedObjectiveC"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.class("Base", name: "Base", parent: "Module"),
                Assembly.class("Generic", name: "Generic", parent: "Module", genericSignature: .init(parameterCount: 1)),
                Assembly.class("Derived", name: "Derived", parent: "Module", superclass: .init(kind: 0, symbol: "Base")),
                Assembly.class("Specialized", name: "Specialized", parent: "Module", superclass: .init(kind: 0, symbol: "Generic")),
                Assembly.class("Foreign", name: "Foreign", parent: "Module", superclass: .init(kind: 1, symbol: "Other_slot")),
                Assembly.class("ObjectiveC", name: "ObjectiveC", parent: "Module", superclass: .init(kind: 3, symbol: "NSObject_slot")),
                Assembly.class("Unreflected", name: "Unreflected", parent: "Module", superclass: .init(kind: 0, symbol: "Base")),
                Assembly.class("UnreflectedForeign", name: "UnreflectedForeign", parent: "Module", superclass: .init(kind: 1, symbol: "Other_slot")),
                Assembly.class("UnreflectedObjectiveC", name: "UnreflectedObjectiveC", parent: "Module", superclass: .init(kind: 3, symbol: "NSObject_slot")),
            ],
            names: ["Base", "Generic", "Derived", "Specialized", "Foreign", "ObjectiveC"].map { Assembly.symbolicName("\($0)_type", context: $0) } + [
                Assembly.symbolicName("Generic_of_Int", context: "Generic", suffix: "ySiG"),
                Assembly.string("Other_type", "5Other4BaseC"),
                Assembly.string("NSObject_type", "So8NSObjectC"),
            ],
            fields: [
                Assembly.fieldDescriptor("Base_fields", typeName: "Base_type", kind: 1),
                Assembly.fieldDescriptor("Generic_fields", typeName: "Generic_type", kind: 1),
                Assembly.fieldDescriptor("Derived_fields", typeName: "Derived_type", superclassName: "Base_type", kind: 1),
                Assembly.fieldDescriptor("Specialized_fields", typeName: "Specialized_type", superclassName: "Generic_of_Int", kind: 1),
                Assembly.fieldDescriptor("Foreign_fields", typeName: "Foreign_type", superclassName: "Other_type", kind: 1),
                Assembly.fieldDescriptor("ObjectiveC_fields", typeName: "ObjectiveC_type", superclassName: "NSObject_type", kind: 7),
            ],
            data: [
                Assembly.slot("Other_slot", target: "$S5Other4BaseCMn"),
                Assembly.slot("NSObject_slot", target: "OBJC_CLASS_$_NSObject"),
            ],
            undefinedSymbols: ["$S5Other4BaseCMn"],
            linkerArguments: ["-lobjc"]
        )
    }

    @Test("A class has its superclass, with generic arguments where a field descriptor has them", arguments: [
        ("Base", nil),
        ("Derived", "Drawing.Base"),
        ("Specialized", "Drawing.Generic<Swift.Int>"),
        ("Foreign", "Other.Base"),
        ("ObjectiveC", "__C.NSObject"),
        // Without a field descriptor, from the class descriptor's reference.
        ("Unreflected", "Drawing.Base"),
        ("UnreflectedForeign", "Other.Base"),
        ("UnreflectedObjectiveC", "__C.NSObject"),
    ] as [(String, String?)])
    func superclasses(className: String, superclassName: String?) throws {
        let library = try UpgradedLibrary(Self.superclassFixture())
        #expect(library.source.skippedRecords.isEmpty)
        #expect(try library.superclassName(of: library.class(named: "Drawing.\(className)")) == superclassName)
    }

    @Test("A class has its methods, their implementations where they were")
    func methods() throws {
        let instanceMethod = 0x10
        let instanceSetter = 0x13
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "Methods",
            types: ["Canvas"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.class("Canvas", name: "Canvas", parent: "Module", methods: [
                    .init(flags: instanceMethod, implementation: "legacy_fixture_function"),
                    .init(flags: instanceSetter, implementation: nil),
                ]),
            ]
        ))
        let canvas = try library.class(named: "Drawing.Canvas")
        #expect(canvas.vTableDescriptorHeader?.vTableOffset == 11)
        #expect(canvas.methodDescriptors.map(\.flags.kind) == [.method, .setter])
        #expect(canvas.methodDescriptors.map(\.flags.isInstance) == [true, true])
        #expect(try canvas.methodDescriptors.map { try $0.implementationAddress(in: library.context) } == [library.offset(ofSymbol: "_legacy_fixture_function"), nil])
        #expect(!canvas.descriptor.hasOverrideTable)
        #expect(!canvas.descriptor.hasResilientSuperclass)
        #expect(canvas.descriptor.metadataNegativeSizeInWordsOrResilientMetadataBounds == 2)
        #expect(canvas.descriptor.metadataPositiveSizeInWordsOrExtraClassFlags == 13)
        #expect(canvas.descriptor.fieldOffsetVectorOffset == 10)
    }

    /// What the tables of a class say about the members they leave out. The
    /// facts are the arguments and not read from the file, so that one class
    /// stands for those of every layout.
    @Test("Only a class with a method table can tell that a member is final, and before Swift 5.0 only one without a superclass", arguments: [
        ([], ["Root", "Derived", "Resilient"]),
        ([.methodOverrides], ["Root"]),
        ([.virtualMethods], []),
        // `Root` may be a class whose superclass could not be read.
        ([.methodOverrides, .someSuperclasses], []),
        ([.someSuperclasses], ["Root", "Derived", "Resilient"]),
        ([.methodOverrides, .virtualMethods], []),
        ([.enclosingTypes, .fieldTypes], ["Root", "Derived", "Resilient"]),
    ] as [(UnrecordedSwiftFacts, [String])])
    func finalMemberEvidence(unrecordedFacts: UnrecordedSwiftFacts, expectedClassNames: [String]) throws {
        let methods = [Assembly.Method(flags: 0x10, implementation: "legacy_fixture_function")]
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "FinalMemberEvidence",
            types: ["Root", "Derived", "Resilient", "Tableless"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.class("Root", name: "Root", parent: "Module", methods: methods),
                Assembly.class("Derived", name: "Derived", parent: "Module", superclass: .init(kind: 0, symbol: "Root"), methods: methods),
                Assembly.class("Resilient", name: "Resilient", parent: "Module", superclass: .init(kind: 1, symbol: "Other_slot"), resilientBounds: "Resilient_bounds", methods: methods),
                Assembly.class("Tableless", name: "Tableless", parent: "Module"),
            ],
            data: [
                Assembly.slot("Other_slot", target: "$S5Other4BaseCMn"),
                "\"_Resilient_bounds\":\n.quad 0\n.long 0\n.long 0",
            ],
            undefinedSymbols: ["$S5Other4BaseCMn"]
        ))
        let classNames = ["Root", "Derived", "Resilient", "Tableless"]
        let classes = try classNames.map { try (name: $0, type: library.class(named: "Drawing.\($0)")) }
        #expect(classes.filter { $0.type.canRecoverFinalMembers(unrecordedFacts: unrecordedFacts) }.map { $0.name } == expectedClassNames)
        // The file's own facts are those of its layout.
        #expect(classes.filter { $0.type.canRecoverFinalMembers(in: library.machOFile) }.map { $0.name } == ["Root"])
    }

    @Test("A class under a resilient superclass refers to it, in this image or another")
    func resilientSuperclasses() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "ResilientSuperclasses",
            types: ["Leaf", "Middle"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                // Its superclass comes later in the list than itself.
                Assembly.class("Leaf", name: "Leaf", parent: "Module", superclass: .init(kind: 0, symbol: "Middle"), resilientBounds: "Leaf_bounds"),
                Assembly.class("Middle", name: "Middle", parent: "Module", superclass: .init(kind: 1, symbol: "Other_slot"), resilientBounds: "Middle_bounds", methods: [
                    .init(flags: 0x10, implementation: "legacy_fixture_function"),
                ]),
            ],
            data: [
                Assembly.slot("Other_slot", target: "$S5Other4BaseCMn"),
                "\"_Leaf_bounds\":\n.quad 0\n.long 0\n.long 0",
                "\"_Middle_bounds\":\n.quad 0\n.long 0\n.long 0",
            ],
            undefinedSymbols: ["$S5Other4BaseCMn"]
        ))
        func superclassReference(of type: Class) throws -> ResolvedTypeReference {
            let resilientSuperclass = try #require(type.resilientSuperclass)
            let kind = try #require(type.descriptor.resilientSuperclassReferenceKind)
            return try TypeReference.forKind(kind, at: resilientSuperclass.superclass.relativeOffset).resolve(at: resilientSuperclass.offset(of: \.superclass), in: library.context)
        }

        let leaf = try library.class(named: "Drawing.Leaf")
        #expect(leaf.descriptor.hasResilientSuperclass)
        #expect(try leaf.descriptor.resilientMetadataBounds(in: library.context).offset == library.offset(ofSymbol: "_Leaf_bounds"))
        guard case .directTypeDescriptor(let localSuperclass) = try superclassReference(of: leaf) else { Issue.record("no direct reference"); return }
        #expect(try localSuperclass?.namedContextDescriptor?.name(in: library.context) == "Middle")

        let middle = try library.class(named: "Drawing.Middle")
        guard case .indirectTypeDescriptor(.symbol(let symbol)?) = try superclassReference(of: middle) else { Issue.record("no reference to another image"); return }
        #expect(symbol.name == "_$S5Other4BaseCMn")
        // What follows the superclass is where a reader looks for it.
        #expect(middle.methodDescriptors.map(\.flags.kind) == [.method])
        #expect(library.source.skippedRecords.isEmpty)
    }

    /// In a segment of its own: the linker reads the class list of `__DATA`,
    /// and this is no class it would take.
    @Test("The metadata of a class refers to the new descriptor")
    func classMetadata() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "ClassMetadata",
            types: ["Canvas"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.class("Canvas", name: "Canvas", parent: "Module"),
            ],
            data: [
                """
                .p2align 3
                "_Canvas_metadata":
                .space 32
                .quad 1
                .space 24
                .quad "_Canvas"
                .quad 0
                """,
            ]
        ).adding(.init("__LEGACY,__objc_classlist", Assembly.slot("Class_list", target: "Canvas_metadata"))))

        let metadata: ClassMetadataObjCInterop = try library.machOFile.readWrapperElement(offset: library.offset(ofSymbol: "_Canvas_metadata"))
        let descriptor = try #require(try metadata.descriptor.resolve(in: library.context))
        #expect(try descriptor.offset == library.class(named: "Drawing.Canvas").descriptor.offset)
    }

    // MARK: - Types imported from C

    @Test("A type imported from C is listed once, and says what it was in C")
    func importedTypes() throws {
        let isCTag = 1, isCTypedef = 2, isSynthesizedRelatedEntity = 8, isReflectable = 4
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "ImportedTypes",
            types: ["Size", "Color", "Size", "Failure", "Color", "Size"],
            records: [
                Assembly.module("C_module", name: "__C"),
                Assembly.module("Synthesized_module", name: "__C_Synthesized"),
                Assembly.type("Size", kind: 17, name: "CGSize", parent: "C_module", kindFlags: isReflectable | isCTag, isUnique: false, layout: [".long 1", ".long 2"]),
                Assembly.type("Color", kind: 16, name: "CGColorRef", parent: "C_module", kindFlags: isReflectable | isCTypedef, isUnique: false, layout: Array(repeating: ".long 0", count: 6)),
                Assembly.type("Failure", kind: 17, name: "CKErrorCode", nameSuffix: "e", parent: "Synthesized_module", kindFlags: isReflectable | isSynthesizedRelatedEntity, isUnique: false, layout: [".long 1", ".long 2"]),
            ],
            names: [
                Assembly.string("Size_type", "So6CGSizeV"),
                Assembly.string("Failure_type", "SC11CKErrorCodeLeV"),
                Assembly.string("Double_type", "Sd"),
                Assembly.fieldNames("width", "nsError"),
            ],
            fields: [
                // Found by the name, which is spelled out.
                Assembly.fieldDescriptor("Size_fields", typeName: "Size_type", fields: [.init(name: "width", typeName: "Double_type", isVariable: true)]),
                Assembly.fieldDescriptor("Failure_fields", typeName: "Failure_type", fields: [.init(name: "nsError", typeName: "Double_type")]),
            ]
        ))
        try #require(library.types.count == 3)
        let (size, color, failure) = (library.types[0], library.types[1], library.types[2])
        #expect(try library.name(of: size) == "__C.CGSize")
        #expect(try library.fields(of: size) == ["var width: Swift.Double"])
        #expect(!size.contextDescriptorWrapper.contextDescriptor.layout.flags.isUnique)

        #expect(try library.name(of: color) == "__C.CGColorRef")
        let colorNode = try SymbolicDemangler.demangleContext(for: color.contextDescriptorWrapper, in: library.context)
        #expect(colorNode.children.first?.kind == .typeAlias)
        let colorImportInfo = try color.typeContextDescriptorWrapper.typeContextDescriptor.typeImportInfo(in: library.context)
        #expect(colorImportInfo?.isCTypedef == true)

        let failureImportInfo = try failure.typeContextDescriptorWrapper.typeContextDescriptor.typeImportInfo(in: library.context)
        #expect(failureImportInfo?.relatedEntityName == "e")
        #expect(try mangleAsString(SymbolicDemangler.demangleContext(for: failure.contextDescriptorWrapper, in: library.context)) == "SC11CKErrorCodeLeV")
        #expect(try library.fields(of: failure) == ["let nsError: Swift.Double"])
        #expect(library.source.skippedRecords.isEmpty)
        #expect(library.source.unrecordedFacts == .everySwift4_2File)
    }

    @Test("A reference to another image's type stays in the list and is no type of this one")
    func externalListEntry() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "ExternalListEntry",
            types: [Assembly.reference(to: "Other_slot", flags: 1), Assembly.reference(to: "Point_slot", flags: 1)],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Point", name: "Point", parent: "Module"),
            ],
            names: [
                Assembly.symbolicName("Point_type", context: "Point_slot", isIndirect: true),
                Assembly.symbolicName("Other_type", context: "Other_slot", isIndirect: true),
                Assembly.fieldNames("next", "other"),
            ],
            fields: [
                Assembly.fieldDescriptor("Point_fields", typeName: "Point_type", fields: [
                    .init(name: "next", typeName: "Point_type"),
                    .init(name: "other", typeName: "Other_type"),
                ]),
            ],
            data: [
                Assembly.slot("Other_slot", target: "$S5Other4BaseCMn"),
                Assembly.slot("Point_slot", target: "Point"),
            ],
            undefinedSymbols: ["$S5Other4BaseCMn"]
        ))
        #expect(try library.typeNames == ["Drawing.Point"])
        #expect(try library.fields(of: library.types[0]) == ["let next: Drawing.Point", "let other: Other.Base"])
        #expect(library.source.skippedRecords.isEmpty)
    }
}

extension LegacyMetadataFixture {
    func adding(_ section: Section) -> Self {
        var fixture = self
        fixture.sections.append(section)
        return fixture
    }
}
