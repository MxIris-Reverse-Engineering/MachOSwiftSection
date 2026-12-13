import Foundation
import MachOKit
import MachOFoundation
import MachOSwiftSection
@_spi(Internals) import MachOCodeReferences
@_spi(Internals) import SwiftInspection
import Demangling

/// The Swift types one image defines, by the addresses code reaches them
/// through: every type context descriptor its `__swift5_types` lists, and
/// each descriptor's metadata accessor.
///
/// Built per image on first use. A type's key — its nominal mangling,
/// `7SwiftUI4TextV` — is built only when someone asks for it: it takes
/// demangling the descriptor's context, tens of microseconds a type.
package final class SwiftTypeIndex: @unchecked Sendable {
    private let image: CodeImage
    private let imageIndex: Int
    private let slide: Int
    private let memory: any CrossReferenceMemory
    private let descriptorsByRuntimeAddress: [UInt: TypeContextDescriptorWrapper]
    private let descriptorsByAccessor: [UInt: UInt]
    private let lock = NSLock()
    private var keysByDescriptor: [UInt: String?] = [:]
    private var descriptorSymbolsStorage: [UInt: String]?

    package init(image: CodeImage, imageIndex: Int, memory: any CrossReferenceMemory) {
        self.image = image
        self.imageIndex = imageIndex
        self.memory = memory
        self.slide = image.slide
        var descriptors: [UInt: TypeContextDescriptorWrapper] = [:]
        var accessors: [UInt: UInt] = [:]
        let wrappers = image.swiftSectionReader.map { Self.typeContextDescriptors(in: $0) } ?? []
        for wrapper in wrappers {
            guard let unslidDescriptor = image.unslidAddress(ofReaderOffset: wrapper.typeContextDescriptor.offset) else { continue }
            let descriptor = image.runtimeAddress(ofUnslid: unslidDescriptor)
            descriptors[descriptor] = wrapper
            // Every type context descriptor holds its metadata accessor as a
            // relative direct pointer at +12.
            guard let relative = memory.load(Int32.self, at: descriptor &+ 12), relative != 0 else { continue }
            accessors[UInt(bitPattern: Int(bitPattern: descriptor &+ 12) &+ Int(relative))] = descriptor
        }
        self.descriptorsByRuntimeAddress = descriptors
        self.descriptorsByAccessor = accessors
    }

    private static func typeContextDescriptors(in reader: some MachOSwiftSectionRepresentableWithCache) -> [TypeContextDescriptorWrapper] {
        (try? reader.swift.typeContextDescriptors) ?? []
    }

    private static func contextNode(of wrapper: TypeContextDescriptorWrapper, in reader: some MachOSwiftSectionRepresentableWithCache) -> Node? {
        try? SymbolicDemangler.demangleContext(for: wrapper.asContextDescriptorWrapper, in: reader.context)
    }

    /// The descriptor of the type whose metadata accessor starts at the
    /// runtime `address`.
    func descriptorLocation(ofAccessorAt address: UInt) -> CodeLocation? {
        descriptorsByAccessor[address].map(location(ofRuntimeAddress:))
    }

    /// Whether a type context descriptor of this image lies at the runtime
    /// `address`.
    package func describesType(descriptorAt address: UInt) -> Bool {
        descriptorsByRuntimeAddress[address] != nil
    }

    /// The descriptor of the type whose metadata lies at the runtime
    /// `address`: a struct, an enum, an optional or an imported type, whose
    /// metadata holds its kind first and its descriptor next. A Swift
    /// class's metadata is its Objective-C class object, which the
    /// Objective-C layer recognizes. `typeIndex` gives the index of the image
    /// the descriptor lies in. The scan and the symbolication read a slot
    /// holding metadata alike.
    package static func descriptorLocation(ofValueMetadataAt address: UInt, in images: CodeImageSet, typeIndex: (Int) -> SwiftTypeIndex) -> CodeLocation? {
        guard address != 0, images.isMapped(runtimeAddress: address, length: 16), let kind = images.memory.load(UInt64.self, at: address) else { return nil }
        // MetadataKind: struct 0x200, enum 0x201, optional 0x202, foreign
        // class 0x203, foreign reference type 0x204.
        guard kind >= 0x200, kind <= 0x204, let descriptor = images.memory.pointer(at: address &+ 8) else { return nil }
        guard let imageIndex = images.imageIndex(containingRuntimeAddress: descriptor) else { return nil }
        let index = typeIndex(imageIndex)
        return index.describesType(descriptorAt: descriptor) ? index.location(ofRuntimeAddress: descriptor) : nil
    }

    /// The runtime address of the metadata accessor of the type whose
    /// descriptor lies at the runtime `descriptor`.
    func accessorAddress(ofDescriptorAt descriptor: UInt) -> UInt? {
        guard descriptorsByRuntimeAddress[descriptor] != nil, let relative = memory.load(Int32.self, at: descriptor &+ 12) else { return nil }
        return relative == 0 ? nil : UInt(bitPattern: Int(bitPattern: descriptor &+ 12) &+ Int(relative))
    }

    /// The key of the type whose descriptor lies at the runtime `address`,
    /// `7SwiftUI4TextV`: the type its `…Mn` symbol names, demangled and
    /// mangled again, so that it is spelled as the keys of demangled names
    /// and symbols are. Without a symbol, the descriptor's context is
    /// demangled instead, which spells a type in a constrained extension with
    /// the extension's requirements (`7SwiftUI7ForEachVAASkRzSHR_rlE16PlaceholderViewsV`
    /// for the symbol's `7SwiftUI7ForEachVAAE16PlaceholderViewsV`, 58 of
    /// SwiftUICore's accessor calls) and loses a private type an extension of
    /// another module's type holds — Foundation's
    /// `Mutex<…>.LockResult` comes out as `15Synchronization5MutexV`.
    package func key(ofDescriptorAt address: UInt) -> String? {
        guard let wrapper = descriptorsByRuntimeAddress[address] else { return nil }
        lock.lock()
        if let known = keysByDescriptor[address] {
            lock.unlock()
            return known
        }
        lock.unlock()
        var key: String?
        // Demangled for the key alone: the shared `NodeCache` would keep
        // every type's tree for the life of the process.
        if let symbol = descriptorSymbols()[address], let node = try? demangleAsNodeTransient(symbol) {
            key = Self.nominalKeys(in: node).first
        }
        if key == nil, let reader = image.swiftSectionReader, let contextNode = Self.contextNode(of: wrapper, in: reader) {
            key = try? mangleAsString(NodeBuilder(kind: .type, children: [contextNode]).node)
        }
        lock.lock()
        keysByDescriptor[address] = key
        lock.unlock()
        return key
    }

    /// The `$s…Mn` symbol at each descriptor, from the symbol table and the
    /// export trie, without the leading underscore; read on first use.
    private func descriptorSymbols() -> [UInt: String] {
        lock.lock()
        defer { lock.unlock() }
        if let descriptorSymbolsStorage { return descriptorSymbolsStorage }
        var symbols: [UInt: String] = [:]
        func consider(_ name: UnsafePointer<CChar>, at address: UInt) {
            guard symbols[address] == nil, descriptorsByRuntimeAddress[address] != nil, name[0] == 0x5F, name[1] == 0x24 else { return }
            let length = strlen(name)
            guard length > 4, name[length - 2] == 0x4D, name[length - 1] == 0x6E else { return }
            symbols[address] = String(cString: name + 1)
        }
        let linkEdit = ImageLinkEdit(image: image, memory: memory)
        for symbolIndex in linkEdit.symbols.indices {
            let entry = linkEdit.symbols[symbolIndex]
            guard ImageLinkEdit.isDefinedInSection(entry), let name = linkEdit.name(ofSymbolAt: symbolIndex) else { continue }
            consider(name, at: image.runtimeAddress(ofUnslid: entry.n_value))
        }
        for exported in image.reader.exportedSymbols {
            guard let offset = exported.offset, exported.name.hasSuffix("Mn") else { continue }
            exported.name.withCString { consider($0, at: image.runtimeAddress(ofUnslid: image.unslidAddress(atHeaderOffset: offset))) }
        }
        descriptorSymbolsStorage = symbols
        return symbols
    }

    /// Where the types whose key is `key` lie. Only the types whose
    /// descriptors give them the name the key ends in — `Text` for
    /// `7SwiftUI4TextV` — have their keys built and compared: building every
    /// type's key, a demangle each, took AppKit's first lookup 0.7 s in a
    /// debug build. A key whose name cannot be read is compared with every
    /// type's.
    package func descriptorLocations(withKey key: String) -> [CodeLocation] {
        var candidates = Array(descriptorsByRuntimeAddress.keys)
        if let typeName = Self.typeName(inKey: key) {
            candidates = typeName.withCString { wantedName in
                candidates.filter { Self.descriptor(at: $0, isNamed: wantedName, in: memory) }
            }
        }
        return candidates.compactMap { address in
            self.key(ofDescriptorAt: address) == key ? location(ofRuntimeAddress: address) : nil
        }
    }

    /// Whether the descriptor at the runtime `address` gives its type the
    /// name `wantedName`: the name it is declared with, or — for a type
    /// imported from C or Objective-C under another Swift name — the name it
    /// has there, which a key spells and the descriptor's import info keeps
    /// after the name: `ResponseDisposition`, then
    /// `NNSURLSessionResponseDisposition`.
    static func descriptor(at address: UInt, isNamed wantedName: UnsafePointer<CChar>, in memory: any CrossReferenceMemory) -> Bool {
        guard let name = name(ofDescriptorAt: address, in: memory) else { return false }
        if strcmp(name, wantedName) == 0 { return true }
        guard hasImportInfo(descriptorAt: address, in: memory) else { return false }
        // Null-terminated strings, each starting with a tag, until an empty one.
        var component = name + strlen(name) + 1
        while component[0] != 0 {
            if component[0] == 0x4E /* N: the ABI name */, strcmp(component + 1, wantedName) == 0 { return true }
            component += strlen(component) + 1
        }
        return false
    }

    /// `TypeContextDescriptorFlags::HasImportInfo`: the third of the
    /// kind-specific flags, the upper half of the descriptor's first word.
    private static func hasImportInfo(descriptorAt address: UInt, in memory: any CrossReferenceMemory) -> Bool {
        guard let flags = memory.load(UInt32.self, at: address) else { return false }
        return flags & (1 << 18) != 0
    }

    /// The name the key's type is declared with — `Text` for
    /// `7SwiftUI4TextV`, `Storage` for a private or a local `Storage` — which
    /// is the name its descriptor gives it. Demangled for this call alone.
    package static func typeName(inKey key: String) -> String? {
        // Global › TypeMetadata › Type › the nominal type: context, name.
        guard let node = try? demangleAsNodeTransient("$s" + key + "N"),
              let nominal = node.children.first?.children.first?.children.first,
              nominal.children.count >= 2
        else { return nil }
        let nameNode = nominal.children[1]
        switch nameNode.kind {
        case .identifier:
            return nameNode.text
        case .privateDeclName, .localDeclName:
            return nameNode.children.last?.text
        default:
            return nil
        }
    }

    /// Reads the descriptors' symbols now, which the first key built would.
    package func readDescriptorSymbols() {
        _ = descriptorSymbols()
    }

    /// Where every type's descriptor lies; for tests.
    package var descriptorAddresses: [UInt] {
        Array(descriptorsByRuntimeAddress.keys)
    }

    /// Whether the descriptors' symbols have been read, and how many keys
    /// are built; for tests.
    package var builtState: (hasReadDescriptorSymbols: Bool, keyCount: Int, typeCount: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (descriptorSymbolsStorage != nil, keysByDescriptor.count, descriptorsByRuntimeAddress.count)
    }

    /// The memory the index takes, with the symbols read and the keys built;
    /// see `ApproximateSize`.
    package var approximateByteCount: Int {
        lock.lock()
        defer { lock.unlock() }
        var byteCount = ApproximateSize.of(descriptorsByRuntimeAddress) + ApproximateSize.of(descriptorsByAccessor) + ApproximateSize.of(keysByDescriptor)
        byteCount = keysByDescriptor.values.reduce(byteCount) { $0 + ($1.map(ApproximateSize.of) ?? 0) }
        if let descriptorSymbolsStorage {
            byteCount = descriptorSymbolsStorage.values.reduce(byteCount + ApproximateSize.of(descriptorSymbolsStorage)) { $0 + ApproximateSize.of($1) }
        }
        return byteCount
    }

    /// The name a descriptor gives its type, `Text` — for a type declared in
    /// Swift, the last component of its key — read without demangling.
    ///
    /// `nil` for any other context descriptor. Only a type descriptor — a
    /// class's, a struct's, an enum's: kinds 16 to 31 in the low five bits of
    /// its flags — keeps its name at +8. An opaque type keeps its generic
    /// header there, whose parameter and requirement counts read as an
    /// offset of 64 KiB a requirement: in a small image, past its end. A type
    /// query meets such descriptors through mangled names' symbolic
    /// references.
    package static func name(ofDescriptorAt address: UInt, in memory: any CrossReferenceMemory) -> UnsafePointer<CChar>? {
        guard address != 0,
              let flags = memory.load(UInt32.self, at: address),
              (16 ... 31).contains(flags & 0x1F),
              let relative = memory.load(Int32.self, at: address &+ 8),
              relative != 0
        else { return nil }
        let name = UInt(bitPattern: Int(bitPattern: address &+ 8) &+ Int(relative))
        guard name != 0 else { return nil }
        return memory.typedPointer(to: CChar.self, at: name, length: 1)
    }

    package func location(ofRuntimeAddress address: UInt) -> CodeLocation {
        CodeLocation(imageIndex: imageIndex, address: UInt64(bitPattern: Int64(bitPattern: UInt64(address)) &- Int64(slide)))
    }
}

// MARK: - Nominal keys

extension SwiftTypeIndex {
    private static let nominalKinds: Set<Node.Kind> = [.structure, .class, .enum, .protocol, .typeAlias, .otherNominalType]
    private static let boundGenericKinds: Set<Node.Kind> = [.boundGenericStructure, .boundGenericClass, .boundGenericEnum, .boundGenericProtocol, .boundGenericOtherNominalType, .boundGenericTypeAlias]

    /// Each nominal type a type node mentions, mangled on its own as a key. A
    /// nested type names its parent only as its context: `Outer.Inner`
    /// mentions `Inner` alone. A generic argument is a type of its own,
    /// whether it binds the type or — `Regex<AnyRegexOutput>.Match` — one of
    /// its parents, which the demangled tree spells as a bound context.
    package static func nominalKeys(in node: Node) -> [String] {
        var keys: [String] = []
        func walk(_ node: Node) {
            if nominalKinds.contains(node.kind) {
                var arguments: [Node] = []
                let unbound = unboundNominal(node, arguments: &arguments)
                if let key = try? mangleAsString(NodeBuilder(kind: .type, children: [unbound]).node) { keys.append(key) }
                arguments.forEach(walk)
                return
            }
            node.children.forEach(walk)
        }
        walk(node)
        return keys
    }

    /// `node` with every bound context along its parents replaced by the
    /// unbound type, and the arguments those contexts bound.
    private static func unboundNominal(_ node: Node, arguments: inout [Node]) -> Node {
        guard let context = node.children.first else { return node }
        var unboundContext: Node?
        if boundGenericKinds.contains(context.kind), let typeNode = context.children.first, let boundType = typeNode.children.first {
            if context.children.count > 1 { arguments.append(context.children[1]) }
            unboundContext = unboundNominal(boundType, arguments: &arguments)
        } else if nominalKinds.contains(context.kind) {
            let unbound = unboundNominal(context, arguments: &arguments)
            if unbound !== context { unboundContext = unbound }
        } else if context.kind == .extension, context.children.count > 1 {
            // A constrained extension's extended type, bound in
            // `Measurement<NSUnitDuration>.FormatStyle.UnitWidth`; the
            // demangled tree holds it with or without a `Type` around it.
            let isWrapped = context.children[1].kind == .type
            guard let extendedType = isWrapped ? context.children[1].children.first : context.children[1] else { return node }
            var unboundExtendedType: Node?
            if boundGenericKinds.contains(extendedType.kind), let typeNode = extendedType.children.first, let boundType = typeNode.children.first {
                if extendedType.children.count > 1 { arguments.append(extendedType.children[1]) }
                unboundExtendedType = unboundNominal(boundType, arguments: &arguments)
            } else if nominalKinds.contains(extendedType.kind) {
                let unbound = unboundNominal(extendedType, arguments: &arguments)
                if unbound !== extendedType { unboundExtendedType = unbound }
            }
            if let unboundExtendedType {
                let replacement = isWrapped ? NodeBuilder(kind: .type, children: [unboundExtendedType]).node : unboundExtendedType
                unboundContext = NodeBuilder(context).removeChild(at: 1).insertChild(replacement, at: 1).node
            }
        }
        guard let unboundContext else { return node }
        return NodeBuilder(node).removeChild(at: 0).insertChild(unboundContext, at: 0).node
    }
}
