@_spi(Internals) import Demangling
import MachOBase
import MachOSwiftSection

/// What the class objects of an image say of its classes, which their
/// descriptors do not: the superclass, and how large the metadata is.
struct Swift3ClassObjects {
    enum Superclass {
        /// The class the runtime puts over every class that has none.
        case runtimeRoot
        case objectiveCClass(name: String)
        /// The declaration of a Swift class.
        case swiftClass(Node)
    }

    /// What Swift 5 has the numbers for in the descriptor, in words.
    struct Bounds {
        /// The destructor and the value witness table, which every class has
        /// in front of its address.
        static let headerSizeInWords: UInt32 = 2

        let negativeSizeInWords: UInt32
        let positiveSizeInWords: UInt32
    }

    private static let wordSize = UInt32(MemoryLayout<UInt64>.size)
    private static let runtimeRootClassName = "SwiftObject"

    private let image: LegacyImage
    private let mangling: Swift3Mangling
    private let graph: Swift3TypeGraph
    /// The class objects, or the patterns for them, by the address of the
    /// descriptor.
    private let objects: [UInt64: UInt64]
    private let patterns: [UInt64: UInt64]

    /// `patterns` is the metadata in the patterns of the generic types.
    init(image: LegacyImage, mangling: Swift3Mangling, graph: Swift3TypeGraph, metadata: [Swift3TypeMetadata], patterns: [Swift3TypeMetadata]) {
        self.image = image
        self.mangling = mangling
        self.graph = graph
        objects = Self.classAddresses(in: metadata)
        self.patterns = Self.classAddresses(in: patterns)
    }

    private static func classAddresses(in metadata: [Swift3TypeMetadata]) -> [UInt64: UInt64] {
        Dictionary(metadata.lazy.filter(\.isClass).map { ($0.descriptorAddress, $0.address) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: - Superclasses

    /// The superclass of the class with the descriptor at `address`, or `nil`
    /// when nothing in the file says it: the runtime fills in a superclass
    /// that is generic, and all those of generic classes.
    func superclass(ofClassAt address: UInt64) throws -> Superclass? {
        guard let classObject = objects[address] else { return nil }
        let fields = RecordFields<ClassMetadataObjCInterop.Layout>(at: classObject)
        switch try image.pointerSlot(at: fields.address(of: \.superclass)) {
        case .null:
            return nil
        case .symbol(let symbolName):
            return try superclass(withSymbol: symbolName)
        case .address(let superclassObject):
            guard try image.isSwiftClass(at: superclassObject) else {
                return try superclass(named: image.objectiveCClassName(at: superclassObject))
            }
            guard let metadata = try Swift3TypeMetadata(classObjectAt: superclassObject, in: image), let entry = graph.entry(at: metadata.descriptorAddress) else {
                throw UnreadableRecordError(reason: "its superclass, the class at \(superclassObject.hexadecimalDescription), cannot be read")
            }
            return .swiftClass(entry.type.declaration.node)
        }
    }

    /// The symbol of a class object: the Objective-C runtime's, or the one of a
    /// Swift class's metadata.
    private func superclass(withSymbol symbolName: String) throws -> Superclass {
        let classSymbolPrefix = "_OBJC_CLASS_$_"
        if symbolName.hasPrefix(classSymbolPrefix) {
            return try superclass(named: String(symbolName.dropFirst(classSymbolPrefix.count)))
        }
        // Behind the underscore every symbol of C begins with.
        guard symbolName.hasPrefix("__T") else {
            throw UnreadableRecordError(reason: "its superclass is the symbol \(symbolName), which is no class")
        }
        return try .swiftClass(classDeclaration(in: mangling.node(mangledAs: String(symbolName.dropFirst()))))
    }

    private func superclass(named runtimeName: String) throws -> Superclass {
        if runtimeName == Self.runtimeRootClassName {
            return .runtimeRoot
        }
        guard runtimeName.hasPrefix("_Tt") else {
            return .objectiveCClass(name: runtimeName)
        }
        return try .swiftClass(classDeclaration(in: mangling.node(mangledAs: runtimeName)))
    }

    private func classDeclaration(in rootNode: Node) throws -> Node {
        guard let classNode = rootNode.first(where: { $0.kind == .class }) else {
            throw UnreadableRecordError(reason: "the name of its superclass is not a class's")
        }
        return classNode
    }

    // MARK: - Bounds

    /// The size of the metadata of the class with the descriptor at `address`,
    /// or `nil` when nothing says it.
    func bounds(ofClassAt address: UInt64) throws -> Bounds? {
        guard let classObject = objects[address] ?? patterns[address] else { return nil }
        let fields = RecordFields<ClassMetadataObjCInterop.Layout>(at: classObject)
        let size = try image.uint32(at: fields.address(of: \.classSize))
        let addressPoint = try image.uint32(at: fields.address(of: \.classAddressPoint))
        guard addressPoint <= size else {
            throw UnreadableRecordError(reason: "its metadata is \(size) bytes, and begins \(addressPoint) bytes into them")
        }
        return Bounds(negativeSizeInWords: addressPoint / Self.wordSize, positiveSizeInWords: (size - addressPoint) / Self.wordSize)
    }
}
