@_spi(Internals) import Demangling

/// What the symbols of an image's mangled names call the types referred to in
/// them.
///
/// The compiler names a string with references in it after its contents
/// (`IRGenMangler::mangleSymbolNameForSymbolicMangling`): `_symbolic `, the
/// mangled name with `____` for the four bytes of each reference, and, behind
/// a space each, what the references stand for. That is a type's whole name,
/// with everything the type is declared in. Every type with a field descriptor
/// has such a symbol, because the descriptor names the type with a reference.
///
/// Several references of one name are spelled with parts of one another, so
/// only the symbols with one are used.
struct Swift4_2ReferenceSymbols {
    /// By the address of the descriptor referred to, in the order of the
    /// records.
    private var typeManglings: [UInt64: [String]] = [:]

    init(names: Swift4_2MangledNames, reflectionRecords: Swift4_2ReflectionRecords, symbolTable: SymbolTableRewriter) {
        var knownAddresses: Set<UInt64> = []
        let namesWithOneReference = reflectionRecords.nameAddresses.compactMap { address -> Swift4_2MangledName? in
            guard knownAddresses.insert(address).inserted, let name = try? names.name(at: address), name.references.count == 1 else { return nil }
            return name
        }
        let symbolsByAddress = symbolTable.symbols(at: Set(namesWithOneReference.map(\.address)))
        for name in namesWithOneReference {
            guard let context = name.references.first?.context else { continue }
            for symbol in symbolsByAddress[name.address] ?? [] {
                guard let typeMangling = name.referent(inSymbolNamed: symbol.name) else { continue }
                typeManglings[context, default: []].append(typeMangling)
            }
        }
    }

    /// The declaration of the type the descriptor at `address` describes, from
    /// the first symbol whose type has the descriptor's name, `typeName`.
    func declarationNode(ofTypeAt address: UInt64, named typeName: String) -> Node? {
        for typeMangling in typeManglings[address] ?? [] {
            guard let rootNode = try? demangleAsNodeTransient("$S" + typeMangling), rootNode.children.count == 1,
                  let declarationNode = rootNode.children.first, [.class, .structure, .enum].contains(declarationNode.kind),
                  declarationNode.declaredTypeName == typeName
            else { continue }
            return declarationNode
        }
        return nil
    }
}

extension Swift4_2MangledName {
    /// What the symbol of the name says its one reference stands for. `nil` for
    /// a symbol that is not this name's.
    fileprivate func referent(inSymbolNamed symbolName: String) -> String? {
        // A respelled name is not what its symbol was made from.
        guard !isRespelled else { return nil }
        let highestControlByte: UInt8 = 0x1F
        var expectedBytes = Array("_symbolic ".utf8)
        for byte in text.utf8 {
            expectedBytes.append(byte)
            if byte <= highestControlByte {
                expectedBytes += "____".utf8
            }
        }
        expectedBytes.append(UInt8(ascii: " "))
        let symbolBytes = symbolName.utf8
        guard symbolBytes.starts(with: expectedBytes) else { return nil }
        return String(decoding: symbolBytes.dropFirst(expectedBytes.count), as: UTF8.self)
    }
}

extension Node {
    /// The name a type is declared with, without the discriminator of a private
    /// one and the number of a local one.
    var declaredTypeName: String? {
        guard let nameNode = children.at(1) else { return nil }
        return nameNode.kind == .identifier ? nameNode.text : nameNode.children.at(1)?.text
    }
}
