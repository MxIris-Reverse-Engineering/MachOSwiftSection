import MachOSwiftSection
@_spi(Internals) import Demangling
@_spi(Internals) import SwiftSymbols

/// What an image's symbols hold of one type's stored properties, by property
/// name — for a reader that has no accessors folded into the fields: the dump,
/// and a specialization of a generic type, whose name no symbol carries
/// (evolution proposal `access-level-recovery`).
package struct StoredPropertySymbols {
    package struct Accessor {
        package let node: NodeReference
        package let entryPoint: AccessLevelRecovery.EntryPoint
    }

    private var accessorsByName: [String: [Accessor]] = [:]
    private let otherSymbolsByName: [String: DemangledSymbol]

    /// `name` and `node` are the declared type's, not a specialization's.
    /// `methodDescriptors` are a class's own: where a strip removed the
    /// accessors' implementation symbols, the names of the descriptors'
    /// symbols still tell which accessors there are. `introducesVTableSlot`
    /// says whether an accessor's implementation has a slot, for an image
    /// that lost the names of the descriptors instead.
    package init(
        ofTypeNamed name: String,
        node: NodeReference,
        methodDescriptors: [MethodDescriptor] = [],
        introducesVTableSlot: (DemangledSymbol) -> Bool = { _ in false },
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) {
        let symbolIndexStore = SwiftSymbolIndexStore.shared
        var accessorSymbolNames: Set<String> = []
        for symbol in symbolIndexStore.memberSymbols(of: .variable(inExtension: false, isStatic: false, isStorage: false), for: name, node: node, in: machO) {
            guard let propertyName = symbol.demangledNode.first(of: .variable)?.identifier else { continue }
            accessorsByName[propertyName, default: []].append(Accessor(node: symbol.demangledNode, entryPoint: .init(symbolName: symbol.name, introducesVTableSlot: introducesVTableSlot(symbol))))
            accessorSymbolNames.insert(symbol.name)
        }
        for methodDescriptor in methodDescriptors {
            guard let member = methodDescriptor.attributedMember(in: machO),
                  let implementationSymbolName = member.implementationSymbolName,
                  !accessorSymbolNames.contains(implementationSymbolName),
                  // An accessor's tree wraps its property's; `static` wraps the accessor's.
                  let propertyName = member.memberNode.children.first?.children.first(where: { $0.kind == .variable })?.identifier
            else { continue }
            accessorsByName[propertyName, default: []].append(Accessor(node: member.memberNode, entryPoint: .init(symbolName: implementationSymbolName, introducesVTableSlot: true)))
        }

        // The one symbol for each property that tells most of it: its `read`
        // accessor over its field offset, which a class keeps for every
        // property, since the accessor's linkage is the property's own.
        var otherSymbolsByName: [String: DemangledSymbol] = [:]
        for symbol in symbolIndexStore.storedPropertySymbols(for: name, node: node, in: machO) {
            guard let propertyName = symbol.demangledNode.first(of: .variable)?.identifier else { continue }
            if otherSymbolsByName[propertyName] == nil || symbol.demangledNode.children.first?.kind != .fieldOffset {
                otherSymbolsByName[propertyName] = symbol
            }
        }
        self.otherSymbolsByName = otherSymbolsByName
    }

    /// Its getter, setter and the like, a class's from its method descriptors
    /// where nothing else is left.
    package func accessors(ofPropertyNamed name: String) -> [Accessor] {
        accessorsByName[name] ?? []
    }

    /// What the image kept of the property apart from its accessors: its
    /// field offset, or its `read` accessor.
    package func otherSymbol(ofPropertyNamed name: String) -> DemangledSymbol? {
        otherSymbolsByName[name]
    }
}

extension AccessLevelRecovery {
    /// The level of a stored property, and whether its setter is narrower.
    package func accessLevel(
        ofStoredPropertyNamed name: String,
        isVariable: Bool,
        in symbols: StoredPropertySymbols,
        traits: ([EntryPoint]) -> MemberTraits = { _ in [] }
    ) -> (answer: Answer?, hasNarrowerSetter: Bool) {
        let accessors = symbols.accessors(ofPropertyNamed: name)
        guard let node = accessors.first?.node else {
            return (accessLevel(ofStoredPropertyWithoutAccessors: symbols.otherSymbol(ofPropertyNamed: name)), false)
        }
        let entryPoints = accessors.map(\.entryPoint)
        let answer = accessLevel(ofMember: node, reachedThrough: entryPoints, traits: traits(entryPoints))
        return (answer, answer?.level == .public && hasNarrowerSetter(propertyReachedThrough: entryPoints, isStoredVariable: isVariable))
    }
}
