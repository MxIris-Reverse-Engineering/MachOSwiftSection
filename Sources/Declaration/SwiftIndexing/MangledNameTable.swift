import MachOSwiftSection
import OrderedCollections
@_spi(Internals) import Demangling
import SwiftDeclaration

/// Every type and protocol one image declares under its mangled name — what
/// `mangleAsString(_:)` makes of the name's node, the spelling a host keeps
/// as an identifier across processes.
///
/// Each name is mangled once, in one walk over the image, and the table reads
/// both ways: from a mangled name to the declaration, and over the
/// declarations in the order the indexer lists them. A name the remangler does
/// not accept is in neither direction. The table covers its own image only.
package struct MangledNameTable: Sendable {
    /// Every type of the image, in the order of
    /// `SwiftDeclarationIndexer.allTypeDefinitions`.
    package let mangledNamesByTypeName: OrderedDictionary<TypeName, String>

    /// Every protocol declared in Swift: those with a protocol descriptor in
    /// the order of `SwiftDeclarationIndexer.allProtocolDefinitions`, then the
    /// `@objc` ones, which have none, in the order of
    /// `SwiftDeclarationIndexer.objcProtocolDefinitions`.
    package let mangledNamesByProtocolName: OrderedDictionary<ProtocolName, String>

    private let typeNamesByMangledName: [String: TypeName]

    private let protocolNamesByMangledName: [String: ProtocolName]

    init(typeNames: some Sequence<TypeName>, protocolNames: some Sequence<ProtocolName>) {
        var mangledNamesByTypeName: OrderedDictionary<TypeName, String> = [:]
        var typeNamesByMangledName: [String: TypeName] = [:]
        for typeName in typeNames {
            guard let mangledName = try? mangleAsString(typeName.node) else { continue }
            mangledNamesByTypeName[typeName] = mangledName
            typeNamesByMangledName[mangledName] = typeName
        }

        var mangledNamesByProtocolName: OrderedDictionary<ProtocolName, String> = [:]
        var protocolNamesByMangledName: [String: ProtocolName] = [:]
        for protocolName in protocolNames {
            guard let mangledName = try? mangleAsString(protocolName.node) else { continue }
            mangledNamesByProtocolName[protocolName] = mangledName
            protocolNamesByMangledName[mangledName] = protocolName
        }

        self.mangledNamesByTypeName = mangledNamesByTypeName
        self.mangledNamesByProtocolName = mangledNamesByProtocolName
        self.typeNamesByMangledName = typeNamesByMangledName
        self.protocolNamesByMangledName = protocolNamesByMangledName
    }

    package func typeName(forMangledName mangledName: String) -> TypeName? {
        typeNamesByMangledName[mangledName]
    }

    package func protocolName(forMangledName mangledName: String) -> ProtocolName? {
        protocolNamesByMangledName[mangledName]
    }
}

extension SwiftDeclarationIndexer {
    /// The mangled names of the types and protocols this indexer's own image
    /// declares; those of its sub-indexers are not in it. Built on first use
    /// after `prepare()`, and again after the image is prepared anew.
    package var mangledNameTable: MangledNameTable {
        allStorageCache.mangledNameTableStorage.table { [self] in
            MangledNameTable(
                typeNames: currentStorage.allTypeDefinitions.keys,
                protocolNames: Array(currentStorage.allProtocolDefinitions.keys) + Array(currentStorage.objcProtocolDefinitions.keys)
            )
        }
    }

    /// The type of this indexer's own image whose mangled name is
    /// `mangledName`, spelled as `mangleAsString(_:)` spells `TypeName.node`:
    /// without a `$s` prefix.
    ///
    /// Sub-indexers are not asked: a type another image declares answers `nil`
    /// here, and its own indexer knows it. Call it after `prepare()`; the first
    /// call mangles every name of the image, the others look one up.
    @_spi(Support) public func typeName(forMangledName mangledName: String) -> TypeName? {
        mangledNameTable.typeName(forMangledName: mangledName)
    }

    /// The protocol of this indexer's own image whose mangled name is
    /// `mangledName`, `@objc` protocols declared in Swift included.
    ///
    /// The spelling and the scope are those of `typeName(forMangledName:)`.
    @_spi(Support) public func protocolName(forMangledName mangledName: String) -> ProtocolName? {
        mangledNameTable.protocolName(forMangledName: mangledName)
    }
}
