import Demangling

extension DemanglingNode {
    /// For the context of a member: the type whose own body may declare it,
    /// `nil` for a context only an extension makes.
    ///
    /// The mangling puts the members of a type with a parameter that may be
    /// `~Copyable` or `~Escapable` in an extension as well: one by the type's
    /// own module, constrained by nothing but that. An extension the source
    /// writes with the same constraints is mangled alike, so the two cannot be
    /// told apart by name.
    package var typeDeclaringMember: Self? {
        guard kind == .extension else { return self }
        // `extension(<extending module>, <extended type>, <signature>?)`
        guard children.count > 2, let extendingModuleName = children[0].text,
              children[1].declaringModuleName == extendingModuleName
        else { return nil }
        var suppressesAProtocol = false
        for requirement in children[2].children {
            switch requirement.kind {
            case .dependentGenericParamCount, .dependentGenericParamPackMarker, .dependentGenericParamValueMarker: continue
            case .dependentGenericInverseConformanceRequirement: suppressesAProtocol = true
            default: return nil
            }
        }
        return suppressesAProtocol ? children[1] : nil
    }

    /// The module at the end of the tree's first children: the one a
    /// declaration or a context belongs to, for a member of an extension the
    /// module that declares the extension.
    package var outermostModuleName: String? {
        var node = self
        while node.kind != .module, let firstChild = node.children.first {
            node = firstChild
        }
        return node.kind == .module ? node.text : nil
    }
}
