import Demangling
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
@_spi(Internals) import SwiftInspection
import Testing

/// A rewritten file, read the way everything above the ABI model reads one.
struct UpgradedLibrary {
    /// The file before it was rewritten.
    let originalFile: MachOFile
    let machOFile: MachOFile
    let source: UpgradedSwiftMetadataSource
    let types: [TypeContextWrapper]

    init(_ originalFile: MachOFile, dependencies: any LegacyDependencyProvider = NoLegacyDependencies()) throws {
        self.originalFile = originalFile
        machOFile = try originalFile.upgradingSwiftMetadata(dependencies: dependencies)
        source = try #require(machOFile.upgradedSwiftMetadataSource)
        types = try machOFile.swift.types
    }

    init(_ fixture: LegacyMetadataFixture, dependencies: any LegacyDependencyProvider = NoLegacyDependencies()) throws {
        try self.init(fixture.machOFile(), dependencies: dependencies)
    }

    var context: MachOContext<MachOFile> {
        machOFile.context
    }

    // MARK: - Types

    var typeNames: [String] {
        get throws { try types.map { try name(of: $0) } }
    }

    func name(of type: TypeContextWrapper, options: DemangleOptions = .default) throws -> String {
        try SymbolicDemangler.demangleContext(for: type.contextDescriptorWrapper, in: context).print(using: options)
    }

    func type(named name: String) throws -> TypeContextWrapper {
        try #require(try types.first { try self.name(of: $0) == name }, "no type \(name)")
    }

    func `class`(named name: String) throws -> Class {
        guard case .class(let type) = try type(named: name) else {
            throw LegacyMetadataFixture.Failure(description: "\(name) is no class")
        }
        return type
    }

    /// The context `type` is declared in.
    func parent(of type: TypeContextWrapper) throws -> ContextDescriptorWrapper {
        try #require(try type.contextDescriptorWrapper.parent(in: context)?.resolved)
    }

    /// Each as `let name: Type`, a case without a payload as `let name`.
    func fields(of type: TypeContextWrapper, options: DemangleOptions = .default) throws -> [String] {
        let fieldDescriptor = try type.typeContextDescriptorWrapper.typeContextDescriptor.fieldDescriptor(in: context)
        return try fieldDescriptor.records(in: context).map { record in
            // The flag's name in Swift 5's reflection headers is `IsVar`.
            let introducer = record.flags.contains(.isVariadic) ? "var" : "let"
            let mangledTypeName = try record.mangledTypeName(in: context)
            let typeDescription = try mangledTypeName.isEmpty ? "" : ": \(print(mangledTypeName, options: options))"
            return try "\(introducer) \(record.fieldName(in: context))\(typeDescription)"
        }
    }

    func superclassName(of type: Class) throws -> String? {
        try type.descriptor.superclassTypeMangledName(in: context).map { try print($0) }
    }

    // MARK: - Generic signatures

    func genericContext(of type: TypeContextWrapper) throws -> GenericContext {
        try #require(try type.contextDescriptorWrapper.genericContext(in: context))
    }

    /// Each as `A: Module.Protocol` or `A == Module.Type`.
    func requirements(of type: TypeContextWrapper) throws -> [String] {
        try genericContext(of: type).requirements.map { requirement in
            let subject = try print(requirement.paramMangledName(in: context))
            switch try requirement.resolvedContent(in: context) {
            case .type(let mangledName):
                return try "\(subject) \(requirement.flags.kind == .sameType ? "==" : ":") \(print(mangledName))"
            case .layout(.class):
                return "\(subject): AnyObject"
            case .protocol(.symbol(let symbol)):
                return "\(subject): \(symbol.name)"
            case .protocol(.element(.objc(let objectiveCProtocol))):
                return try "\(subject): \(objectiveCProtocol.name(in: context))"
            case .protocol(.element(.swift(let swiftProtocol))):
                return try "\(subject): \(SymbolicDemangler.demangleContext(for: .protocol(swiftProtocol), in: context).print(using: .default))"
            case .conformance, .invertedProtocols:
                throw LegacyMetadataFixture.Failure(description: "a constraint no old compiler writes")
            }
        }
    }

    // MARK: - Names and places

    func print(_ mangledName: MangledName, options: DemangleOptions = .default) throws -> String {
        try SymbolicDemangler.demangleType(for: mangledName, in: context).print(using: options)
    }

    /// Where the symbol `name` of the original file is, as records of the
    /// rewritten one count offsets.
    func offset(ofSymbol name: String) throws -> Int {
        try machOFile.resolveOffset(at: originalFile.symbolAddress(name))
    }

    func skippedAddresses(of section: String) -> [UInt64] {
        source.skippedRecords.filter { $0.section == section }.map(\.address)
    }
}
