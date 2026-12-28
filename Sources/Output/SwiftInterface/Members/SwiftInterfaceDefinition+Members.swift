import Demangling
import MachOKitExtensions
import MachOSwiftSection
import SwiftDeclaration
import SwiftSymbols

extension SwiftInterfaceDefinition {
    /// The members the block declares that the image keeps a symbol of, in
    /// declaration order: stored properties, then the other members, then
    /// `deinit`.
    ///
    /// Every member the block prints an address for is here. So are two kinds
    /// it does not print, which have code all the same: what a folded macro
    /// attribute stands for, and the storage and projection a property wrapper
    /// synthesizes. A class's `init` is here by the function that allocates;
    /// the declaration model does not keep the one a subclass calls.
    /// A member of a nested type belongs to that type's entry. Two members
    /// the linker folded into one function are both listed, with one address.
    ///
    /// Indexes the definition, as printing it does; throws, listing nothing,
    /// when that fails.
    public func members(in machO: some MachOSwiftSectionRepresentableWithCache) throws -> [SwiftInterfaceMember] {
        let builder = MemberBuilder(machO: machO)
        switch self {
        case .type(let typeDefinition):
            try typeDefinition.index(in: machO)
            return builder.members(ofType: typeDefinition)
        case .protocol(let protocolDefinition):
            try protocolDefinition.index(in: machO)
            let requirements = builder.members(of: protocolDefinition, areRequirements: true)
            guard protocolDefinition.printsDefaultImplementationExtensionsAfterDeclaration else { return requirements }
            return try requirements + protocolDefinition.defaultImplementationExtensions.flatMap { try builder.members(ofExtension: $0) }
        case .extension(let extensionDefinition):
            return try builder.members(ofExtension: extensionDefinition)
        case .objcProtocol(let objcProtocolDefinition):
            // Its requirements have no symbols.
            return try objcProtocolDefinition.defaultImplementationExtensions.flatMap { try builder.members(ofExtension: $0) }
        case .objcCategoryConformance:
            return []
        }
    }
}

private struct MemberBuilder<MachO: MachOSwiftSectionRepresentableWithCache> {
    let machO: MachO

    func members(ofExtension extensionDefinition: ExtensionDefinition) throws -> [SwiftInterfaceMember] {
        try extensionDefinition.index(in: machO)
        return members(of: extensionDefinition)
    }

    func members(ofType typeDefinition: TypeDefinition) -> [SwiftInterfaceMember] {
        let storedProperties = typeDefinition.fields.compactMap { field in
            member(
                identifier: MemberIdentifier.identifier(ofFieldNamed: field.name),
                name: field.name,
                parameterLabels: nil,
                kind: .variable,
                isStatic: false,
                isRequirement: false,
                accessors: field.accessors
            )
        }
        return storedProperties + members(of: typeDefinition) + (deinitializer(of: typeDefinition).map { [$0] } ?? [])
    }

    func members(of definition: some Definition, areRequirements: Bool = false) -> [SwiftInterfaceMember] {
        definition.constructors.map { member(for: $0, kind: .initializer, isStatic: false, isRequirement: areRequirements) }
            + definition.orderedMembers.compactMap { member(for: $0, isRequirement: areRequirements) }
    }

    private func member(for orderedMember: OrderedMember, isRequirement: Bool) -> SwiftInterfaceMember? {
        let identifier = MemberIdentifier.identifier(of: orderedMember)
        return switch orderedMember {
        case .allocator(let function):
            member(for: function, kind: .allocator, isStatic: false, isRequirement: isRequirement)
        case .function(let function):
            member(for: function, kind: .function, isStatic: function.isGlobalOrStatic, isRequirement: isRequirement)
        case .variable(let variable):
            member(identifier: identifier, name: variable.name, parameterLabels: nil, kind: .variable, isStatic: variable.isGlobalOrStatic, isRequirement: isRequirement, accessors: variable.accessors)
        case .subscript(let subscriptDefinition):
            member(identifier: identifier, name: "subscript", parameterLabels: subscriptDefinition.node.declaredParameterLabels, kind: .subscript, isStatic: subscriptDefinition.isStatic, isRequirement: isRequirement, accessors: subscriptDefinition.accessors)
        }
    }

    private func member(for function: FunctionDefinition, kind: SwiftInterfaceMember.Kind, isStatic: Bool, isRequirement: Bool) -> SwiftInterfaceMember {
        // An initializer's definition is nameless.
        let name = switch kind {
        case .initializer, .allocator: "init"
        case .function, .variable, .subscript, .deinitializer: function.name
        }
        return SwiftInterfaceMember(
            identifier: MemberIdentifier.identifier(of: function),
            name: name,
            fullName: Self.fullName(name, parameterLabels: function.node.declaredParameterLabels),
            kind: kind,
            isStatic: isStatic,
            isRequirement: isRequirement,
            implementations: [implementation(function.symbol, as: .body)]
        )
    }

    /// `nil` when the image keeps neither an accessor of the property nor its
    /// storage.
    private func member(identifier: String, name: String, parameterLabels: [String?]?, kind: SwiftInterfaceMember.Kind, isStatic: Bool, isRequirement: Bool, accessors: [Accessor]) -> SwiftInterfaceMember? {
        let implementations = accessors.map { accessor in
            implementation(accessor.symbol, as: accessor.kind == .none ? .storage : .accessor(accessor.kind))
        }
        guard !implementations.isEmpty else { return nil }
        return SwiftInterfaceMember(identifier: identifier, name: name, fullName: Self.fullName(name, parameterLabels: parameterLabels), kind: kind, isStatic: isStatic, isRequirement: isRequirement, implementations: implementations)
    }

    private static func fullName(_ name: String, parameterLabels: [String?]?) -> String {
        guard let parameterLabels else { return name }
        return "\(name)(\(parameterLabels.map { "\($0 ?? "_"):" }.joined()))"
    }

    private func deinitializer(of typeDefinition: TypeDefinition) -> SwiftInterfaceMember? {
        guard let deallocatorSymbol = typeDefinition.deallocatorSymbol else { return nil }
        return SwiftInterfaceMember(
            identifier: MemberIdentifier.deinitializer,
            name: "deinit",
            fullName: "deinit",
            kind: .deinitializer,
            isStatic: false,
            isRequirement: false,
            implementations: [implementation(deallocatorSymbol, as: .body)]
                + (typeDefinition.destructorSymbol.map { [implementation($0, as: .destructor)] } ?? [])
        )
    }

    private func implementation(_ symbol: DemangledSymbol, as role: SwiftInterfaceMember.Implementation.Role) -> SwiftInterfaceMember.Implementation {
        SwiftInterfaceMember.Implementation(role: role, symbolName: symbol.name, address: machO.address(forOffset: symbol.offset))
    }
}
