import Foundation
import Testing
import MachOKit
import MachOFoundation
@testable import MachOSwiftSection
import SwiftSectionFixtureSupport

/// Descriptors that lie behind zero-filled memory and name code in front of it. A
/// relative field counts in memory, where the zero-filled part takes addresses it
/// does not take in the file: added to a file offset the number led 256 KB before
/// the function, into another one or out of the image.
///
/// The library is linked at zero, so the offset of code in the file is its address
/// in the symbol table.
@Suite
struct LateSegmentRelativeFieldTests {
    private static let source = """
    public protocol Shape { func area() -> Int }
    extension Shape { public func area() -> Int { 1 } }
    public struct Box<Element> { var element: Element }
    extension Box: Sequence, IteratorProtocol where Element: Shape { public mutating func next() -> Int? { nil } }
    open class Animal { public var legs = 4; public init() {}; open func walk() -> Int { legs * 3 } }
    open class Dog: Animal { override open func walk() -> Int { 5 } }
    nonisolated(unsafe) public var zeroFilledMemory = InlineArray<0x40000, UInt8>(repeating: 0)
    """

    private static func library() throws -> MachOFile {
        let file = try MachOFile(url: FixtureCompiler.shared.dynamicLibrary(
            named: "LateDescriptors",
            language: .swift,
            source: source,
            arguments: ["-swift-version", "5", "-enable-library-evolution", "-target", "arm64-apple-macosx26.0"] + ["__const", "__constg_swiftt"].flatMap { section in
                ["-Xlinker", "-rename_section", "-Xlinker", "__TEXT", "-Xlinker", section, "-Xlinker", "__RODATA", "-Xlinker", section]
            }
        ))
        let late = try #require(file.segments64.first { $0.segmentName == "__RODATA" })
        try #require(late.virtualMemoryAddress != late.fileOffset, "the segment is not displaced, so this shows nothing")
        return file
    }

    /// The addresses of the functions the symbol table names.
    private static func functionAddresses(of file: MachOFile) throws -> Set<Int> {
        let text = try #require(file.segments64.first { $0.segmentName == "__TEXT" })
        return Set(file.symbols.map(\.offset).filter { $0 > 0 && $0 < text.fileSize })
    }

    @Test func everyMethodsImplementationIsAFunction() throws {
        let file = try Self.library()
        let functions = try Self.functionAddresses(of: file)
        let classes = try file.swift.typeContextDescriptors.compactMap(\.class).map { try Class(descriptor: $0, in: file.context) }
        let methods = try classes.flatMap(\.methodDescriptors).compactMap { try $0.implementationAddress(in: file.context) }
        let overrides = try classes.flatMap(\.methodOverrideDescriptors).compactMap { try $0.implementationAddress(in: file.context) }
        #expect(methods.count >= 2)
        #expect(!overrides.isEmpty)
        #expect((methods + overrides).allSatisfy { functions.contains($0) }, "\((methods + overrides).map { String($0, radix: 16) })")
    }

    @Test func everyWitnessesImplementationIsAFunction() throws {
        let file = try Self.library()
        let functions = try Self.functionAddresses(of: file)
        // An associated type's witness is a mangled name, marked by its lowest bit.
        let witnesses = try file.swift.protocolConformances.flatMap(\.resilientWitnesses).compactMap { try $0.implementationAddress(in: file.context) }.filter { $0.isMultiple(of: 2) }
        #expect(!witnesses.isEmpty)
        #expect(witnesses.allSatisfy { functions.contains($0) }, "\(witnesses.map { String($0, radix: 16) })")
    }

    @Test func aRequirementsDefaultImplementationIsAFunction() throws {
        let file = try Self.library()
        let functions = try Self.functionAddresses(of: file)
        let defaults = try file.swift.protocols.flatMap(\.requirements).compactMap { try $0.defaultImplementationAddress(in: file.context) }
        #expect(!defaults.isEmpty)
        #expect(defaults.allSatisfy { functions.contains($0) }, "\(defaults.map { String($0, radix: 16) })")
    }

    @Test func aKeyPathsAccessorsAreFunctions() throws {
        let file = try Self.library()
        let functions = try Self.functionAddresses(of: file)
        let symbol = try #require(file.symbols.first { $0.name.hasSuffix("4legsSivpMV") })
        let descriptor: PropertyDescriptor = try PropertyDescriptor.resolve(at: file.resolveOffset(at: UInt64(symbol.offset)), in: file.context)
        let body = try #require(try descriptor.computedPropertyBody(in: file.context))
        let getter = try #require(try body.getterAddress(in: file.context))
        let setter = try #require(try body.setterAddress(in: file.context))
        #expect(functions.contains(getter) && functions.contains(setter), "\(String(getter, radix: 16)), \(String(setter, radix: 16))")
        // The identifier is the property's descriptor in the class's vtable, as late
        // as the property descriptor is.
        let identifier = try #require(try body.identifierAddress(in: file.context))
        #expect(file.symbols.contains { $0.name.contains("4legsSiv") && file.resolveOffset(at: UInt64($0.offset)) == identifier }, "\(String(identifier, radix: 16))")
    }

    @Test func aGenericStructsPatternLeadsToItsValueWitnessTable() throws {
        let file = try Self.library()
        let box = try #require(try file.swift.typeContextDescriptors.compactMap(\.struct).first { try $0.name(in: file.context) == "Box" })
        let header = try #require(try box.typeGenericContext(in: file.context)).header
        let pattern: GenericValueMetadataPattern = try GenericValueMetadataPattern.resolve(at: #require(header.resolvedDirectOffset(from: \.defaultInstantiationPattern, in: file)), in: file.context)
        let table = try #require(file.symbols.first { $0.name.hasSuffix("3BoxVWV") })
        #expect(try pattern.valueWitnessesAddress(in: file.context) == file.resolveOffset(at: UInt64(table.offset)))
    }
}
