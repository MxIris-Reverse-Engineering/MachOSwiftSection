import MachODependencies
import TypeRelationships

/// `swift-section hierarchy`: print what a type derives from — a class's
/// superclasses, the protocols a protocol refines, the protocols a struct or
/// enum conforms to.
public struct TypeHierarchyRequest: Sendable, Equatable {
    /// A runtime name (`NSButton`) or mangled name, else a Swift type's
    /// qualified name (`SwiftUI.NSHostingView`), else its own name
    /// (`NSHostingView`). The first of these that finds a type is the only one
    /// tried, and every type it finds is reported.
    public var typeName: String
    /// The image the name is looked up in. The type may be one the image only
    /// refers to.
    public var source: MachOSource
    /// Where the images a standalone binary links are looked for, when a level
    /// is declared by one of them. Named paths are consulted first, then what
    /// the binary's location implies, then the running system's shared cache.
    public var dependencySearchPaths: [DependencySearchPath]
    /// Whether a class's levels also list the protocols each adopts, with the
    /// ones those refine underneath. Finding them can mean indexing more
    /// images. The other kinds of type list protocols either way.
    public var includesAdoptedProtocols: Bool
    public var report: RelationshipReport
    public var destination: ProductDestination

    public init(
        typeName: String,
        source: MachOSource,
        dependencySearchPaths: [DependencySearchPath] = [],
        includesAdoptedProtocols: Bool = false,
        report: RelationshipReport = .text,
        destination: ProductDestination = .output
    ) {
        self.typeName = typeName
        self.source = source
        self.dependencySearchPaths = dependencySearchPaths
        self.includesAdoptedProtocols = includesAdoptedProtocols
        self.report = report
        self.destination = destination
    }

    /// Indexes the image, then the dependencies declaring what it leads to —
    /// those only — and delivers the report. A level whose image cannot be
    /// found keeps its name, and a warning says so.
    ///
    /// Throws `TypeRelationshipsRequestError.typeNotFound` when the image has
    /// no type by the name.
    public func run(output: some SwiftSectionOutput) async throws {
        var loader = RelationshipGraphLoader(dependencySearchPaths: dependencySearchPaths, output: output)
        try await loader.insertImage(from: source)

        // Looked up before any dependency is indexed, so that a dependency's
        // types of the same name do not join the ones the image has.
        let types = loader.graph.types(named: typeName)
        guard !types.isEmpty else {
            throw TypeRelationshipsRequestError.typeNotFound(name: typeName, searchedImagePaths: loader.graph.imagePaths)
        }

        var results = try self.results(for: types, in: loader.graph)
        while try await loader.insertImages(declaring: Self.undeclaredTypes(in: results)) {
            results = try self.results(for: types, in: loader.graph)
        }

        let undeclaredTypeNames = Self.undeclaredTypes(in: results).map(\.qualifiedName)
        if !undeclaredTypeNames.isEmpty {
            output.reportWarning("warning: no dependency found declares \(undeclaredTypeNames.joined(separator: ", ")); name the image that does with --dependency-search-path")
        }

        let document = RelationshipReportDocument(searchedImagePaths: loader.graph.imagePaths, results: results)
        try destination.deliver(document.rendered(as: report), to: output, announcingFileWith: { "Report written to \($0)" })
    }

    // MARK: - Results

    func results(for types: [RelatedType], in graph: RelationshipGraph) throws -> [RelationshipReportDocument.Result] {
        try types.map { foundType in
            // A type the image only refers to is known by its declaration as
            // soon as the image declaring it is in the graph.
            let type = foundType.imagePath == nil ? graph.representative(of: foundType) : foundType
            let nodes: [RelationshipReportDocument.Node]
            switch type.kind {
            case .objcClass, .swiftClass:
                nodes = try classNodes(above: type, superclasses: graph.superclassChain(of: type)[...], in: graph)
            case .objcProtocol, .swiftProtocol, .swiftStruct, .swiftEnum:
                nodes = try graph.ancestors(of: type).map(RelationshipReportDocument.Node.init)
            }
            return RelationshipReportDocument.Result(type: type, nodes: nodes)
        }
    }

    /// What is listed under a class: the protocols it adopts, when asked for,
    /// then its superclass with its own underneath.
    ///
    /// Built from the superclass chain rather than taken from the tree
    /// `ancestors(of:)` walks, which ends at a superclass no image declares
    /// where the chain goes on.
    private func classNodes(above type: RelatedType, superclasses: ArraySlice<RelatedType>, in graph: RelationshipGraph) throws -> [RelationshipReportDocument.Node] {
        var nodes: [RelationshipReportDocument.Node] = []
        if includesAdoptedProtocols {
            nodes = try graph.ancestors(of: type)
                .filter { $0.type.kind == .objcProtocol || $0.type.kind == .swiftProtocol }
                .map(RelationshipReportDocument.Node.init)
        }
        if let superclass = superclasses.first {
            try nodes.append(RelationshipReportDocument.Node(type: superclass, children: classNodes(above: superclass, superclasses: superclasses.dropFirst(), in: graph)))
        }
        return nodes
    }

    /// The types of the results no image of the graph declares, each once, in
    /// the order listed.
    private static func undeclaredTypes(in results: [RelationshipReportDocument.Result]) -> [RelatedType] {
        var undeclaredTypes: [RelatedType] = []
        func collect(from type: RelatedType) {
            if type.imagePath == nil, !undeclaredTypes.contains(type) {
                undeclaredTypes.append(type)
            }
        }
        func collect(from nodes: [RelationshipReportDocument.Node]) {
            for node in nodes {
                collect(from: node.type)
                collect(from: node.children)
            }
        }
        for result in results {
            collect(from: result.type)
            collect(from: result.nodes)
        }
        return undeclaredTypes
    }
}
