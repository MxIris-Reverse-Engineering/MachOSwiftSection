import Demangling
import SwiftDeclaration

extension NodeReference {
    /// The parameter labels of the function, initializer or subscript this
    /// member's tree declares, `nil` for a parameter without one; `nil` for a
    /// tree that declares none of these, a property's among them.
    var declaredParameterLabels: [String?]? {
        // The outermost one: a member of a type declared in a function has that
        // function further down, in its context.
        guard let declaration = memberSubtree.first(of: .function, .allocator, .constructor, .subscript) else { return nil }
        let labels = declaration.children.first { $0.kind == .labelList }?.children.map { $0.kind == .identifier ? $0.text : nil } ?? []
        guard let parameters = declaration.parameterTypes else { return labels }
        return parameters.enumerated().map { index, parameter in
            if index < labels.count {
                labels[index]
            } else {
                parameter.children.first { $0.kind == .tupleElementName }?.text
            }
        }
    }

    /// The parameters of the function type this declaration has, a generic
    /// one's behind its signature.
    private var parameterTypes: [NodeReference]? {
        var type = children.last { $0.kind == .type }?.children.first
        if let genericType = type, genericType.kind == .dependentGenericType {
            type = genericType.children.last?.children.first
        }
        guard let argumentTuple = type?.children.first(where: { $0.kind == .argumentTuple }),
              let argument = argumentTuple.children.first?.children.first
        else { return nil }
        return argument.kind == .tuple ? Array(argument.children) : [argument]
    }
}
