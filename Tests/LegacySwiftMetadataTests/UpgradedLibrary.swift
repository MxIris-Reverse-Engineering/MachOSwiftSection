import Demangling
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
@_spi(Internals) import SwiftInspection
import SwiftSectionFixtureSupport
@_spi(Internals) import SwiftSymbols
import Testing

/// Knows no other image. What would need one is left out and reported.
struct NoLegacyDependencies: LegacyDependencyProvider {
    func image(installedAt installPath: String) -> LegacyImage? {
        nil
    }
}

extension UnrecordedSwiftFacts {
    // By their bits: the facts are public and coded as a number, which has to
    // go on meaning the same.

    /// What no file of Swift 4.2 says, whatever is in it: which methods
    /// override one, what protocols ask for besides the protocols they
    /// refine, which conformances Swift 5 counts as retroactive, and the names
    /// of some protocol requirements.
    static let everySwift4_2File = Self(rawValue: 1 << 0 | 1 << 5 | 1 << 9 | 1 << 10)
    static let someSuperclasses = Self(rawValue: 1 << 8)
    static let someGenericRequirements = Self(rawValue: 1 << 2)
}

/// A rewritten file, read the way everything above the ABI model reads one.
struct UpgradedLibrary {
    /// The file before it was rewritten.
    let originalFile: MachOFile
    let machOFile: MachOFile
    let source: UpgradedSwiftMetadataSource
    let types: [TypeContextWrapper]

    init(_ originalFile: MachOFile, dependencies: any LegacyDependencyProvider = NoLegacyDependencies()) throws {
        try self.init(originalFile: originalFile, upgradedFile: originalFile.upgradingSwiftMetadata(dependencies: dependencies))
    }

    /// A file rewritten by the test itself.
    init(originalFile: MachOFile, upgradedFile: MachOFile) throws {
        self.originalFile = originalFile
        machOFile = upgradedFile
        source = try #require(machOFile.upgradedSwiftMetadataSource)
        // Some images have conformances and no types.
        let hasTypes = machOFile.sections64.contains { $0.sectionName == "__swift5_types" }
        types = try hasTypes ? machOFile.swift.types : []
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

    /// The mangled name of the type of each field, as the file spells it. A
    /// reference is its control byte.
    func fieldTypeSpellings(of type: TypeContextWrapper) throws -> [String] {
        let fieldDescriptor = try type.typeContextDescriptorWrapper.typeContextDescriptor.fieldDescriptor(in: context)
        return try fieldDescriptor.records(in: context).map { try $0.mangledTypeName(in: context).typeString }
    }

    // MARK: - Generic signatures

    func genericContext(of type: TypeContextWrapper) throws -> GenericContext {
        try #require(try type.contextDescriptorWrapper.genericContext(in: context))
    }

    func requirements(of type: TypeContextWrapper) throws -> [String] {
        try descriptions(of: genericContext(of: type).requirements)
    }

    /// What each constraint is on, as the file spells it. A reference is its
    /// control byte.
    func constrainedTypeSpellings(of type: TypeContextWrapper) throws -> [String] {
        try genericContext(of: type).requirements.map { try $0.paramMangledName(in: context).typeString }
    }

    /// Each as `A: Module.Protocol` or `A == Module.Type`.
    func descriptions(of requirements: [GenericRequirementDescriptor]) throws -> [String] {
        try requirements.map { requirement in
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

    // MARK: - Protocols

    /// The protocols of the list.
    var protocols: [MachOSwiftSection.`Protocol`] {
        get throws { try machOFile.swift.protocols }
    }

    func name(of swiftProtocol: MachOSwiftSection.`Protocol`) throws -> String {
        try SymbolicDemangler.demangleContext(for: .protocol(swiftProtocol.descriptor), in: context).print(using: .default)
    }

    func `protocol`(named name: String) throws -> MachOSwiftSection.`Protocol` {
        try #require(try protocols.first { try self.name(of: $0) == name }, "no protocol \(name)")
    }

    /// The constraints on `Self`, which a mangled name has as `A`.
    func signature(of swiftProtocol: MachOSwiftSection.`Protocol`) throws -> [String] {
        try descriptions(of: swiftProtocol.requirementInSignatures.map(\.descriptor))
    }

    // MARK: - Conformances

    var conformances: [ProtocolConformance] {
        get throws { try machOFile.swift.protocolConformances }
    }

    /// As `Module.Type: Module.Protocol`, with a symbol for what another image
    /// has.
    func description(of conformance: ProtocolConformance) throws -> String {
        try "\(conformingTypeName(of: conformance)): \(protocolName(of: conformance))"
    }

    private func conformingTypeName(of conformance: ProtocolConformance) throws -> String {
        switch conformance.typeReference {
        case .directTypeDescriptor(let descriptor?):
            return try SymbolicDemangler.demangleContext(for: descriptor, in: context).print(using: .default)
        case .indirectTypeDescriptor(.symbol(let symbol)?), .indirectObjCClass(.symbol(let symbol)?):
            return symbol.name
        case .directObjCClassName(let name?):
            return name
        case .directTypeDescriptor, .indirectTypeDescriptor, .directObjCClassName, .indirectObjCClass:
            throw LegacyMetadataFixture.Failure(description: "the conformance names no type, or one of this image through a slot")
        }
    }

    private func protocolName(of conformance: ProtocolConformance) throws -> String {
        switch conformance.protocol {
        case .symbol(let symbol)?:
            return symbol.name
        case .element(let descriptor)?:
            return try SymbolicDemangler.demangleContext(for: .protocol(descriptor), in: context).print(using: .default)
        case nil:
            throw LegacyMetadataFixture.Failure(description: "the conformance names no protocol")
        }
    }

    var conformanceDescriptions: [String] {
        get throws { try conformances.map { try description(of: $0) } }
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

// MARK: - Symbols

extension UpgradedLibrary {
    /// The names of the symbols at `offset`, sorted.
    func symbolNames(at offset: Int) -> [String] {
        machOFile.symbols(offset: offset)?.map(\.name).sorted() ?? []
    }

    /// The name of each requirement of the protocol, found as the interface
    /// finds it: by the address of the record, among the symbols of that
    /// protocol.
    func requirementNames(of swiftProtocol: MachOSwiftSection.`Protocol`) throws -> [String?] {
        let protocolName = try SymbolicDemangler.demangleContext(for: .protocol(swiftProtocol.descriptor), in: context).print(using: .interfaceTypeBuilderOnly)
        return swiftProtocol.requirements.map { requirement in
            SwiftSymbolIndexStore.shared.symbols(
                for: requirement.offset,
                ownedBy: protocolName,
                ownerKind: .protocol,
                printedWith: .interfaceTypeBuilderOnly,
                in: machOFile
            ).first?.name
        }
    }
}

// MARK: - Private types

extension UpgradedLibrary {
    /// How a type goes that nothing in the file says the surroundings of: by
    /// where the anonymous context at `symbol` is in the original file.
    func positionName(of typeName: String, in scope: String, anonymousContext symbol: String) throws -> String {
        try "\(scope).(\(typeName) in $\(String(originalFile.symbolAddress("_\(symbol)"), radix: 16)))"
    }
}
