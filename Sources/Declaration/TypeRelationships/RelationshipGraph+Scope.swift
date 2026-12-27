extension RelationshipGraph {
    /// The nodes for types of `imagePaths`, and those leading to one: a node
    /// for another image's type, or for a type no image declares, stays only
    /// for what is underneath it.
    ///
    /// An Objective-C protocol counts as a type of every image carrying a copy,
    /// and a C type as one of every image with a descriptor of it. A node
    /// standing for a copy outside `imagePaths` moves onto the first one inside
    /// them, by path.
    public func nodes(_ nodes: [RelationshipNode], leadingInto imagePaths: Set<String>) -> [RelationshipNode] {
        nodes.compactMap { node in
            var type = node.type
            if let declaringImagePath = type.imagePath, !imagePaths.contains(declaringImagePath) {
                if type.kind == .objcProtocol {
                    type = objcProtocolCopy(named: type.name, preferring: imagePaths) ?? type
                } else if isImportedFromC(type) {
                    type = importedTypeCopy(named: type.name, preferring: imagePaths) ?? type
                }
            }
            let children = self.nodes(node.children, leadingInto: imagePaths)
            let isInImages = type.imagePath.map { imagePaths.contains($0) } ?? false
            guard isInImages || !children.isEmpty else { return nil }
            // One none of the images has a copy of keeps the one it had.
            return RelationshipNode(type: isInImages ? type : node.type, children: children)
        }
    }
}
