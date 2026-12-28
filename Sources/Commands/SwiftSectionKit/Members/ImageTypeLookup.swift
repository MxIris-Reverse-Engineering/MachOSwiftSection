@_spi(Internals) import Demangling
import MachOFoundation
import MachOKit
import MachOSwiftSection
import ObjCIndexing
import ObjCMetadataSource
import SwiftDeclaration
@_spi(Support) import SwiftIndexing
@_spi(Support) import SwiftInterface
import SwiftObjCInterop
@_spi(Support) import TypeRelationships

/// What one image holds about the types of one name, on both sides of the
/// language boundary: what a request about a single type works on.
///
/// A name is looked up as `TypeHierarchyRequest.typeName` is, over the same
/// relationship tables, but only in the image itself: a type it merely extends
/// is found for the extensions, and no dependency is read.
struct ImageTypeLookup {
    /// A declaration of the image's Objective-C metadata, under the name its
    /// index has it by.
    enum ObjCDeclaration: Hashable {
        case `class`(name: String)
        case `protocol`(name: String)
        case category(uniqueName: String)

        var name: String {
            switch self {
            case .class(let name), .protocol(let name), .category(let name): name
            }
        }
    }

    /// One type a name stands for.
    struct FoundType {
        /// The type as Swift knows it: `nil` for one written in Objective-C.
        let swiftSide: RelatedType?

        /// The type as Objective-C knows it: `nil` for one it does not, and
        /// for another image's Swift class, whose categories here are listed
        /// with its Swift side.
        let objcSide: RelatedType?

        /// The Swift entries about the type; empty for one the image neither
        /// declares in Swift nor extends there.
        let entries: [SwiftInterfaceEntry]

        /// The class or protocol itself, then the image's categories on it.
        let objcDeclarations: [ObjCDeclaration]
    }

    let catalog: SwiftInterfaceEntryCatalog<MachOFile>

    /// `nil` for an image without Objective-C metadata.
    let objcIndexer: ObjCInterfaceIndexer<MachOFile>?

    let imagePath: String

    private let machOFile: MachOFile

    private let graph: RelationshipGraph

    /// - Parameter indexer: The image's Swift side, prepared.
    init(preparedIndexer indexer: SwiftDeclarationIndexer<MachOFile>, output: some SwiftSectionOutput) async throws {
        let machOFile = indexer.machO
        let imagePath = RelationshipGraphLoader.imagePath(of: machOFile)
        var graph = RelationshipGraph()
        try await graph.insert(SwiftRelationshipTable(indexer: indexer, imagePath: imagePath))

        var objcIndexer: ObjCInterfaceIndexer<MachOFile>?
        // A kernel has none, and at its addresses the index would stop the
        // process.
        if machOFile.hasObjCRelationshipMetadata {
            let failureDetector = ObjCIndexingFailureDetector()
            let preparedObjCIndexer = ObjCInterfaceIndexer(
                machO: machOFile,
                imagePath: imagePath,
                suppliedClasses: ObjCSuppliedClass.swiftClassesWithoutClassObjects(in: machOFile),
                recordsRelationships: true,
                eventHandler: { failureDetector.handle($0) }
            )
            try await preparedObjCIndexer.prepare()
            if let relationshipTable = preparedObjCIndexer.relationshipTable {
                graph.insert(relationshipTable)
            }
            let failureDescriptions = failureDetector.failureDescriptions(for: machOFile)
            if !failureDescriptions.isEmpty {
                output.reportWarning("warning: \(imagePath) could not be read in full: \(failureDescriptions.joined(separator: "; "))")
            }
            objcIndexer = preparedObjCIndexer
        }

        self.catalog = SwiftInterfaceEntryCatalog(indexer: indexer)
        self.objcIndexer = objcIndexer
        self.imagePath = imagePath
        self.machOFile = machOFile
        self.graph = graph
    }

    // MARK: - Lookup

    /// The types `name` names, in order of qualified name.
    ///
    /// Throws `TypeRelationshipsRequestError.typeNotFound` when the image
    /// neither declares nor refers to one.
    func types(named name: String) throws -> [FoundType] {
        let types = graph.types(named: name)
        guard !types.isEmpty else {
            throw TypeRelationshipsRequestError.typeNotFound(name: name, searchedImagePaths: [imagePath])
        }
        return types.map { type in
            let counterpart = graph.counterpart(of: type)
            let isKnownToSwift = switch type.kind {
            case .objcClass, .objcProtocol: false
            case .swiftClass, .swiftStruct, .swiftEnum, .swiftProtocol: true
            }
            let objcDeclarations = objcDeclarations(of: type, counterpart: counterpart)
            // A class without a class object has a name and members on the
            // Objective-C side, but no type of the graph for it.
            let objcSide = isKnownToSwift ? counterpart ?? objcDeclarations.lazy.compactMap(relatedType(of:)).first : type
            return FoundType(
                swiftSide: isKnownToSwift ? type : counterpart,
                objcSide: objcSide,
                entries: entries(about: type),
                objcDeclarations: objcDeclarations
            )
        }
    }

    // MARK: - Swift

    private func entries(about type: RelatedType) -> [SwiftInterfaceEntry] {
        switch type.kind {
        case .objcClass:
            let classNode = ObjCRuntimeNames.classNode(forRuntimeName: type.name, in: machOFile)
            return catalog.entries(for: TypeName(node: Self.typeNode(wrapping: classNode), kind: .class))
        case .objcProtocol:
            let protocolNode = ObjCRuntimeNames.protocolNode(forRuntimeName: type.name, in: machOFile)
            return catalog.entries(for: ProtocolName(node: Self.typeNode(wrapping: protocolNode)))
        case .swiftClass:
            return declarationNode(ofTypeNamed: type.name).map { catalog.entries(for: TypeName(node: $0, kind: .class)) } ?? []
        case .swiftStruct:
            return declarationNode(ofTypeNamed: type.name).map { catalog.entries(for: TypeName(node: $0, kind: .struct)) } ?? []
        case .swiftEnum:
            return declarationNode(ofTypeNamed: type.name).map { catalog.entries(for: TypeName(node: $0, kind: .enum)) } ?? []
        case .swiftProtocol:
            return declarationNode(ofTypeNamed: type.name).map { catalog.entries(for: ProtocolName(node: $0)) } ?? []
        }
    }

    /// `nil` for the qualified name a type goes by that cannot be mangled.
    private func declarationNode(ofTypeNamed mangledName: String) -> NodeReference? {
        guard let symbolNode = try? demangleAsNodeTransient("$s\(mangledName)"), let declarationNode = symbolNode.children.first else { return nil }
        return Self.typeNode(wrapping: declarationNode)
    }

    private static func typeNode(wrapping declarationNode: Node) -> NodeReference {
        NodeReference(interning: declarationNode.kind == .type ? declarationNode : .createTransient(kind: .type, children: [declarationNode]))
    }

    // MARK: - Objective-C

    private func objcDeclarations(of type: RelatedType, counterpart: RelatedType?) -> [ObjCDeclaration] {
        guard let objcIndexer else { return [] }
        switch type.kind {
        case .objcClass, .swiftClass:
            let classNames = graph.objcNames(ofClass: type)
            let declaredClassNames = classNames.filter { objcIndexer.classRecord(forName: $0) != nil || objcIndexer.suppliedClassRecord(forName: $0) != nil }
            let categoryNames = classNames.flatMap { objcIndexer.relationshipTable?.categoryNames(ofClassNamed: $0) ?? [] }
            return declaredClassNames.map { .class(name: $0) } + categoryNames.map { .category(uniqueName: $0) }
        case .objcProtocol, .swiftProtocol:
            let protocolNames = [type, counterpart].compactMap(\.self).filter { $0.kind == .objcProtocol }.map(\.name)
            return protocolNames.filter { objcIndexer.protocolRecord(forName: $0) != nil }.map { .protocol(name: $0) }
        case .swiftStruct, .swiftEnum:
            return []
        }
    }

    /// `nil` for a category: its class is another image's, which a standalone
    /// file knows by a symbol, and that is no name to give out.
    private func relatedType(of declaration: ObjCDeclaration) -> RelatedType? {
        switch declaration {
        case .class(let name):
            return RelatedType(kind: .objcClass, name: name, qualifiedName: name, imagePath: imagePath)
        case .protocol(let name):
            return RelatedType(kind: .objcProtocol, name: name, qualifiedName: name, imagePath: imagePath)
        case .category:
            return nil
        }
    }
}
