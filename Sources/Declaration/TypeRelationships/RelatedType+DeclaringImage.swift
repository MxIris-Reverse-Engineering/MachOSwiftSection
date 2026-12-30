import MachOKit

extension RelatedType {
    /// The first of `images` whose export trie has the type's declaration.
    ///
    /// Reads no metadata and indexes nothing, so it can go through every image
    /// of a dyld shared cache: a host asks it which image to index next for a
    /// type it knows by a relationship alone. An image that only re-exports the
    /// declaration, as an umbrella framework does, is not the answer.
    ///
    /// Knows a Swift type by its name in the mangling of Swift 4.2 and later. A
    /// file of Swift 3.0 to 4.0 exports the type under another one, and has to
    /// be handed over as `upgradingSwiftMetadata()` rewrites it to be found.
    ///
    /// `nil` for a type no image exports — a private one, or one of an image
    /// that is not among them — and for an Objective-C protocol, which has no
    /// symbol: every image naming one carries a copy of it.
    public func declaringImage(among images: some Sequence<MachOFile>) -> MachOFile? {
        guard let symbolName = exportedDeclarationSymbolName else { return nil }
        var symbolNames = [symbolName]
        if symbolName.hasPrefix("_$s") {
            // Swift 4.2 begins a mangled name with `$S`, 5.0 and later with
            // `$s`; the rest of a declaration's name is the same.
            symbolNames.append("_$S\(symbolName.dropFirst(3))")
        }
        return images.first { image in
            guard let exportTrie = image.exportTrie else { return false }
            // A re-export is listed without an offset.
            return symbolNames.contains { exportTrie.search(by: $0)?.offset != nil }
        }
    }

    /// The symbol the image declaring the type exports for another image to
    /// name it by.
    var exportedDeclarationSymbolName: String? {
        switch kind {
        case .objcClass: "_OBJC_CLASS_$_\(name)"
        case .objcProtocol: nil
        case .swiftClass, .swiftStruct, .swiftEnum: "_$s\(name)Mn"
        // A protocol descriptor's symbol has no operator for the kind of the
        // context it describes: `…4ViewP` becomes `…4ViewMp`. The standard
        // library's short names (`SQ`) have none to drop.
        case .swiftProtocol: "_$s\(name.hasSuffix("P") ? String(name.dropLast()) : name)Mp"
        }
    }
}
