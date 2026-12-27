import Foundation
import Testing
import MachOKit
import MachOFoundation
@testable import MachOSwiftSection
@testable import SwiftDump
import SwiftDeclarationRendering
@_spi(Support) import SwiftInterface
@_spi(Support) import SwiftPrinting
import SwiftSectionFixtureSupport
import SwiftSectionTestingSupport
import Semantic

/// What a descriptor written against another module's resilient declaration
/// says, in the dump and the interface: vtable slots counted from the class's
/// own members, and a witness beside the requirement's default.
@Suite(.serialized, ExclusiveImageAccess(ResilientDescriptorProbe.moduleName))
struct ResilientDescriptorDumpTests {
    private static let relativeQualifier = "relative to the class's own members"
    private static let overriddenQualifier = "relative to the overridden class's own members"

    private func dumpOfChild(in machO: some MachOSwiftSectionRepresentableWithCache & FieldLayoutRenderable) async throws -> String {
        try await dump(ofClassNamed: "Child", in: machO)
    }

    private func dump(ofClassNamed className: String, in machO: some MachOSwiftSectionRepresentableWithCache & FieldLayoutRenderable) async throws -> String {
        var configuration = DumperConfiguration.demangleOptions(.test)
        configuration.printVTableOffset = true
        for descriptorWrapper in try machO.swift.typeContextDescriptors {
            guard case .class(let descriptor) = descriptorWrapper, try descriptor.name(in: machO.context) == className else { continue }
            return try await Class(descriptor: descriptor, in: machO.context).dump(using: configuration, in: machO).string
        }
        Issue.record("no class named \(className)")
        return ""
    }

    private func firstImplementationOffsetOfChild(in machOImage: MachOImage) throws -> Int {
        for descriptorWrapper in try machOImage.swift.typeContextDescriptors {
            guard case .class(let descriptor) = descriptorWrapper, try descriptor.name(in: machOImage.context) == "Child" else { continue }
            return try #require(try Class(descriptor: descriptor, in: machOImage.context).methodDescriptors.first?.implementationOffset)
        }
        throw FixtureLookupFailure()
    }

    private struct FixtureLookupFailure: Swift.Error {}

    /// The offsets of a printed declaration's `// VTable offset…` comments.
    private func vtableOffsets(in text: String) -> [(qualifier: String, offset: Int)] {
        text.components(separatedBy: "\n").compactMap { line in
            guard let commentRange = line.range(of: "// VTable offset"), let separator = line.range(of: ": ", range: commentRange.upperBound ..< line.endIndex),
                  let offset = Int(line[separator.upperBound...].trimmingCharacters(in: .whitespaces))
            else { return nil }
            return (String(line[commentRange.upperBound ..< separator.lowerBound]), offset)
        }
    }

    /// A file does not hold the superclass's length, so the slot says what it
    /// is counted from. It read `// VTable offset: 1`, a word of the
    /// metadata's header.
    @Test func aSlotUnderAResilientSuperclassReadFromAFileIsMarkedRelative() async throws {
        let machOFile = try ResilientDescriptorProbe.machOFile()
        let dumped = vtableOffsets(in: try await dumpOfChild(in: machOFile))
        #expect(!dumped.isEmpty)
        #expect(dumped.allSatisfy { $0.qualifier.contains(Self.relativeQualifier) }, "\(dumped)")

        var configuration = SwiftInterfaceBuilderConfiguration()
        configuration.printConfiguration.printVTableOffset = true
        let builder = try SwiftInterfaceBuilder(configuration: configuration, eventHandlers: [], in: machOFile)
        try await builder.prepare()
        let printed = vtableOffsets(in: try await builder.printRoot().string)
        #expect(printed.contains { $0.qualifier.contains(Self.relativeQualifier) }, "\(printed)")
        // `Plain` has no superclass, and its slots are the metadata's.
        #expect(printed.contains { !$0.qualifier.contains(Self.relativeQualifier) }, "\(printed)")
    }

    /// An override fills a slot of the class that declares the method, and
    /// that is whose members its number counts from: `Grandchild` has a slot 1
    /// of `Child`'s and one of its own.
    @Test func anOverridesSlotReadFromAFileNamesTheClassItIsCountedFrom() async throws {
        let machOFile = try ResilientDescriptorProbe.machOFile()
        let slots = vtableOffsets(in: try await dump(ofClassNamed: "Grandchild", in: machOFile))
        #expect(slots.filter { $0.qualifier.contains(Self.overriddenQualifier) }.count == 1, "\(slots)")
        #expect(slots.contains { $0.qualifier.contains(Self.relativeQualifier) }, "\(slots)")

        var configuration = SwiftInterfaceBuilderConfiguration()
        configuration.printConfiguration.printVTableOffset = true
        let builder = try SwiftInterfaceBuilder(configuration: configuration, eventHandlers: [], in: machOFile)
        try await builder.prepare()
        let interface = try await builder.printRoot().string
        let printed = vtableOffsets(in: interface)
        #expect(printed.filter { $0.qualifier.contains(Self.overriddenQualifier) }.count == 1, "\(printed)")

        // The superclass's slots come before the class's own in the metadata,
        // and so do the members in them, whatever number each is given.
        let overrideRange = try #require(interface.range(of: "override func otherMethod()"))
        let ownMethodRange = try #require(interface.range(of: "func grandchildMethod()"))
        #expect(overrideRange.lowerBound < ownMethodRange.lowerBound, "\(interface)")
    }

    /// In-process the superclass's descriptor is at hand, so the slot is the
    /// metadata's — read before anything has used the class: the word the
    /// runtime keeps the sum in is still empty then.
    @Test func aSlotUnderAResilientSuperclassReadInProcessIsTheMetadatas() async throws {
        let machOImage = try ResilientDescriptorProbe.loadedImage()
        let slots = vtableOffsets(in: try await dumpOfChild(in: machOImage))
        let firstSlot = try #require(slots.first)
        #expect(!firstSlot.qualifier.contains(Self.relativeQualifier))
        // The slot holds the implementation the first method descriptor names.
        let implementationAddress = try UInt(bitPattern: machOImage.ptr) + UInt(firstImplementationOffsetOfChild(in: machOImage))
        #expect(try ResilientDescriptorProbe.metadataWord(at: firstSlot.offset) == implementationAddress, "slot \(firstSlot.offset)")
    }

    /// The witness has no symbol left and the requirement has a default: the
    /// dump printed the default's address for the witness's.
    @Test func aWitnessWithoutASymbolShowsItsOwnAddress() async throws {
        let machOImage = try ResilientDescriptorProbe.loadedImage()
        var configuration = DumperConfiguration.demangleOptions(.test)
        configuration.printMemberAddress = true
        var checkedWitnessCount = 0
        for conformanceDescriptor in try machOImage.swift.protocolConformanceDescriptors {
            let conformance = try ProtocolConformance(descriptor: conformanceDescriptor, in: machOImage.context)
            for witness in conformance.resilientWitnesses {
                guard let implementationOffset = witness.implementationOffset,
                      case .element(let requirement)? = try witness.requirement(in: machOImage.context),
                      let defaultImplementationOffset = requirement.defaultImplementationOffset, defaultImplementationOffset != implementationOffset
                else { continue }
                checkedWitnessCount += 1
                let dumped = try await conformance.dump(using: configuration, in: machOImage).string
                #expect(!dumped.contains("sub_" + machOImage.addressString(forOffset: defaultImplementationOffset)), "\(dumped)")
                #expect(dumped.contains("sub_" + machOImage.addressString(forOffset: implementationOffset)), "\(dumped)")
            }
        }
        #expect(checkedWitnessCount > 0, "the probe should hold a witness beside a default")
    }
}

private enum ResilientDescriptorProbe {
    static let moduleName = "ResilientDescriptorProbe"
    private static let baseModuleName = "ResilientDescriptorBase"

    private static let baseSource = """
    open class ResilientBase {
        public var first: Int = 1
        public init() {}
        open func inherited() -> Int { 1 }
    }

    public protocol Described {
        func describe() -> Int
    }

    extension Described {
        public func describe() -> Int { 41 }
    }
    """

    private static let source = """
    import ResilientDescriptorBase

    open class Plain {
        public init() {}
        open func plainMethod() -> Int { 5 }
    }

    open class Child: ResilientBase {
        open func ownMethod() -> Int { 7 }
        open func otherMethod() -> Int { 8 }
    }

    open class Grandchild: Child {
        open override func otherMethod() -> Int { 9 }
        open func grandchildMethod() -> Int { 10 }
    }

    struct Conformer: Described {
        var stored: Int
        func describe() -> Int { stored &* 3 }
    }

    @_cdecl("resilientDescriptorProbeChildMetadata")
    public func childMetadata() -> UnsafeRawPointer { unsafeBitCast(Child.self as AnyObject.Type, to: UnsafeRawPointer.self) }

    @_cdecl("resilientDescriptorProbeDescribe")
    public func describeConformer() -> Int { (Conformer(stored: 2) as any Described).describe() }
    """

    private static let libraryResult: Result<URL, any Swift.Error> = Result {
        let target = ["-swift-version", "5", "-target", "arm64-apple-macos15.0"]
        let moduleDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("\(moduleName)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: moduleDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: moduleDirectory) }
        let base = try FixtureCompiler.shared.dynamicLibrary(
            named: baseModuleName,
            language: .swift,
            source: baseSource,
            arguments: target + ["-enable-library-evolution", "-emit-module", "-emit-module-path", moduleDirectory.appendingPathComponent("\(baseModuleName).swiftmodule").path]
        )
        let baseDirectory = base.deletingLastPathComponent().path
        // `-x` drops the local symbols, `Conformer.describe()` and its
        // witness among them, as an OS framework has them dropped.
        return try FixtureCompiler.shared.dynamicLibrary(
            named: moduleName,
            language: .swift,
            source: source,
            arguments: target + ["-I", moduleDirectory.path, "-L", baseDirectory, "-l\(baseModuleName)", "-Xlinker", "-rpath", "-Xlinker", baseDirectory, "-Xlinker", "-x"]
        )
    }

    static func machOFile() throws -> MachOFile { try HostSlice.machOFile(at: libraryResult.get()) }

    static func loadedImage() throws -> MachOImage {
        let libraryURL = try libraryResult.get()
        _ = libraryURL.path.withCString { dlopen($0, RTLD_NOW) }
        return try #require(MachOImage(name: libraryURL.deletingPathExtension().lastPathComponent), "the probe library did not load in-process: \(dlerror().map { String(cString: $0) } ?? "")")
    }

    private static func childMetadata() throws -> UnsafeRawPointer {
        let handle = try #require(try libraryResult.get().path.withCString { dlopen($0, RTLD_NOW) })
        let function = unsafeBitCast(try #require(dlsym(handle, "resilientDescriptorProbeChildMetadata")), to: (@convention(c) () -> UnsafeRawPointer).self)
        return function()
    }

    /// The address in the word at `slot` of `Child`'s metadata, without a
    /// signature.
    static func metadataWord(at slot: Int) throws -> UInt {
        try childMetadata().load(fromByteOffset: slot * 8, as: UInt.self) & 0x0000_7FFF_FFFF_FFFF
    }
}
