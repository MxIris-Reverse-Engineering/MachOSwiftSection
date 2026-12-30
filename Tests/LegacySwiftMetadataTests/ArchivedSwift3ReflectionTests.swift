import Foundation
import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
import Testing

/// Apple's Malware Removal Tool as macOS 10.14 came with it: an app compiled
/// with Swift 3.0.2 that brings the libraries of that release along, all with
/// what the compiler writes for reflection. The system's own libraries of the
/// time have none of that. Only one Mac has the files.
struct BundledSwift3App {
    static let contentsPath = "/Volumes/RE/macOS/10.14-beta.1/System/Library/CoreServices/MRT.app/Contents"
    static let isAvailable = FileManager.default.fileExists(atPath: contentsPath + "/MacOS/MRT")

    static func library(at path: String) throws -> UpgradedLibrary {
        try UpgradedLibrary(ArchivedSystem.machOFile(at: "\(contentsPath)/\(path)"))
    }
}

@Suite(.enabled(if: BundledSwift3App.isAvailable, "needs an app compiled with Swift 3"))
struct ArchivedSwift3ReflectionTests {
    /// The expected numbers are counted in the records by other means: the
    /// properties and the cases with a payload, of all types but those from C.
    /// These have no field descriptor.
    @Test("Everything recorded for reflection is read", arguments: [
        ("MacOS/MRT", 191),
        ("Frameworks/libswiftCore.dylib", 529),
        ("Frameworks/libswiftCoreGraphics.dylib", 1),
        ("Frameworks/libswiftDarwin.dylib", 1),
        ("Frameworks/libswiftDispatch.dylib", 28),
        ("Frameworks/libswiftFoundation.dylib", 77),
        ("Frameworks/libswiftObjectiveC.dylib", 3),
    ])
    func everyRecord(path: String, expectedFieldCount: Int) throws {
        let library = try BundledSwift3App.library(at: path)
        // Two closures of Foundation capture an Objective-C block, whose lowered
        // type has another spelling now. Nothing here prints captures.
        let skippedRecords = library.source.skippedRecords.filter { $0.section.hasPrefix("__swift3_") && !($0.section == "__swift3_capture" && $0.reason.contains("'XFdCb_")) }
        #expect(skippedRecords.isEmpty, "\(skippedRecords)")
        #expect(!library.source.unrecordedFacts.contains(.superclasses))
        #expect(!library.source.unrecordedFacts.contains(.associatedTypeWitnesses))

        var fieldCount = 0
        for type in library.types {
            let typeName = try library.name(of: type)
            // `NSRegularExpression.Options` is in an extension of the class.
            guard !typeName.hasPrefix("__C."), !typeName.hasPrefix("(extension in __C):") else { continue }
            let records = try type.typeContextDescriptorWrapper.typeContextDescriptor.fieldDescriptor(in: library.context).records(in: library.context)
            let typedFieldCount = try records.count { try !$0.mangledTypeName(in: library.context).isEmpty }
            let expectedTypedFieldCount = switch type {
            case .enum(let enumType): enumType.descriptor.numberOfPayloadCases
            case .struct, .class: records.count
            }
            #expect(typedFieldCount == expectedTypedFieldCount, "\(typeName)")
            fieldCount += typedFieldCount
        }
        #expect(fieldCount == expectedFieldCount)
    }

    @Test("A class has the superclass recorded among the associated types", arguments: [
        ("MacOS/MRT", "MRT.SnakeFamilyA", "MRT.FileAndAgentFamily"),
        ("MacOS/MRT", "MRT.MRTFileInfo", "__C.NSObject"),
        // The class objects have neither.
        ("Frameworks/libswiftCore.dylib", "Swift._NativeSetStorageImpl", "Swift.ManagedBuffer<Swift._HashedContainerStorageHeader, Swift.UInt8>"),
        ("Frameworks/libswiftCore.dylib", "Swift._AnyCollectionBox", "Swift._AnySequenceBox<A>"),
        // Generic, and a root class.
        ("Frameworks/libswiftCore.dylib", "Swift.ManagedBuffer", nil),
        // Its class object has a class of the runtime's that nobody wrote.
        ("Frameworks/libswiftCore.dylib", "Swift._SwiftNativeNSArray", nil),
    ] as [(String, String, String?)])
    func superclasses(path: String, className: String, superclassName: String?) throws {
        let library = try BundledSwift3App.library(at: path)
        #expect(try library.superclassName(of: library.class(named: className)) == superclassName)
    }
}
