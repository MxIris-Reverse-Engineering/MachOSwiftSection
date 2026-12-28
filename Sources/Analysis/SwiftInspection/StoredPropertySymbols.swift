import MachOSwiftSection
@_spi(Internals) import Demangling
@_spi(Internals) import SwiftSymbols

/// What an image's symbols hold of one type's stored properties, by property
/// name — for a reader that has no accessors folded into the fields: the dump,
/// a specialization of a generic type, whose name no symbol carries, and a
/// type whose parameter may be `~Copyable`, whose members are indexed as an
/// extension's (evolution proposal `access-level-recovery`).
package struct StoredPropertySymbols {
    private struct Accessor {
        let node: NodeReference
        let symbolName: String
    }

    private var accessorsByName: [String: [Accessor]] = [:]
    private let otherSymbolsByName: [String: DemangledSymbol]

    /// `name` and `node` are the declared type's, not a specialization's.
    /// `vtableSlotMembers` are a class's, as the symbols of its method
    /// descriptors name them: where a strip removed the accessors'
    /// implementation symbols, they still tell which accessors there are.
    package init(
        ofTypeNamed name: String,
        node: NodeReference,
        vtableSlotMembers: [MethodDescriptorAttribution.AttributedMember] = [],
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) {
        let symbolIndexStore = SwiftSymbolIndexStore.shared
        var accessorSymbolNames: Set<String> = []
        for isInExtension in [false, true] {
            for symbol in symbolIndexStore.memberSymbols(of: .variable(inExtension: isInExtension, isStatic: false, isStorage: false), for: name, node: node, in: machO) {
                guard let variableNode = symbol.demangledNode.first(of: .variable),
                      let propertyName = variableNode.identifier,
                      variableNode.children.first?.typeDeclaringMember != nil
                else { continue }
                accessorsByName[propertyName, default: []].append(Accessor(node: symbol.demangledNode, symbolName: symbol.name))
                accessorSymbolNames.insert(symbol.name)
            }
        }
        for member in vtableSlotMembers {
            guard let implementationSymbolName = member.implementationSymbolName,
                  !accessorSymbolNames.contains(implementationSymbolName),
                  // An accessor's tree wraps its property's; `static` wraps the accessor's.
                  let propertyName = member.memberNode.children.first?.children.first(where: { $0.kind == .variable })?.identifier
            else { continue }
            accessorsByName[propertyName, default: []].append(Accessor(node: member.memberNode, symbolName: implementationSymbolName))
        }

        // The one symbol for each property that tells most of it: its
        // property descriptor, all that a strip leaves of a public `@objc
        // dynamic` one; then its `read` accessor, whose linkage is the
        // property's own; then its field offset, which a class keeps for
        // every property.
        let kindsByWhatTheyTell: [Node.Kind] = [.fieldOffset, .readAccessor, .yieldingBorrowAccessor, .propertyDescriptor]
        func rank(_ symbol: DemangledSymbol) -> Int {
            symbol.demangledNode.children.first.flatMap { kindsByWhatTheyTell.firstIndex(of: $0.kind) } ?? -1
        }
        var otherSymbolsByName: [String: DemangledSymbol] = [:]
        for symbol in symbolIndexStore.storedPropertySymbols(for: name, node: node, in: machO) {
            guard let propertyName = symbol.demangledNode.first(of: .variable)?.identifier else { continue }
            if otherSymbolsByName[propertyName].map(rank) ?? -1 < rank(symbol) {
                otherSymbolsByName[propertyName] = symbol
            }
        }
        self.otherSymbolsByName = otherSymbolsByName
    }

    /// One of the symbols of the property's getter, setter and the like, and
    /// the names of them all — a class's from its method descriptors where
    /// nothing else is left.
    fileprivate func accessors(ofPropertyNamed name: String) -> (node: NodeReference, symbolNames: [String])? {
        guard let accessors = accessorsByName[name], let node = accessors.first?.node else { return nil }
        return (node, accessors.map(\.symbolName))
    }

    /// What the image kept of the property apart from its accessors: its
    /// property descriptor, its `read` accessor, or its field offset.
    fileprivate func otherSymbol(ofPropertyNamed name: String) -> DemangledSymbol? {
        otherSymbolsByName[name]
    }
}

extension AccessLevelRecovery {
    /// The level of a stored property, and whether its setter is narrower.
    package func accessLevel(
        ofStoredPropertyNamed name: String,
        isVariable: Bool,
        in symbols: StoredPropertySymbols,
        isReachedThroughAnotherDeclaration: ([String]) -> Bool = { _ in false }
    ) -> (answer: Answer?, hasNarrowerSetter: Bool) {
        guard let (node, symbolNames) = symbols.accessors(ofPropertyNamed: name) else {
            return (accessLevel(ofStoredPropertyWithoutAccessors: symbols.otherSymbol(ofPropertyNamed: name)), false)
        }
        let answer = accessLevel(ofMember: node, reachedThrough: symbolNames, isReachedThroughAnotherDeclaration: isReachedThroughAnotherDeclaration(symbolNames))
        return (answer, answer?.level == .public && hasNarrowerSetter(ofProperty: node, reachedThrough: symbolNames, isStoredVariable: isVariable))
    }
}
