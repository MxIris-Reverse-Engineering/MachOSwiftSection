@_spi(Internals) import Demangling

/// Type trees in which a generic-argument substitution meets a declaration:
/// a node that names a function, an initializer, a property or an extension
/// by its own mangling, whose signature spells the parameters of THAT
/// declaration's generic context, not the ones being bound.
///
/// Every substitution over a demangled type (the opaque-type rewriter,
/// `GenericArgumentBinding`, the static layout engine's environment, the
/// wrapped-property recovery) must substitute the type arguments around such
/// a declaration and leave the declaration itself as it is. Substituted, the
/// declaration names one that does not exist: a remangled lookup of it fails
/// and the printed `@_opaqueReturnTypeOf("…")` is wrong.
///
/// Every shape binds the same parameters: `(0, 0)` is `Swift.Int` and
/// `(1, 0)` is `Swift.String` (``argumentsByDepth``). The type arguments a
/// shape expects substituted spell only `(0, 0)`, so a substitution that
/// binds depth 0 alone can run over every shape too.
package enum GenericSubstitutionBoundaryShape: String, CaseIterable, Sendable {
    /// The underlying type of SwiftUI's `popover(isPresented:attachmentAnchor:arrowEdge:content:)`
    /// — an opaque type of `popoverCore(isPresented:attachmentAnchor:arrowEdges:isDetachable:content:)`,
    /// named by its declaration, whose own `Content` parameter is `qd__`,
    /// the parameter `(1, 0)`.
    case nestedOpaqueTypeDeclaration
    /// `Outer<A>.f(_:_:).Local`, a type declared in a method of a bound
    /// generic type: the parent's argument is substituted, the method's
    /// signature `(A, A1) -> ()` is the method's.
    case localTypeInGenericMethod
    /// `Outer<A>.Inner` declared in `extension Outer where A: Equatable`:
    /// the parent's argument is substituted, the extension's signature is
    /// the extension's.
    case typeInConstrainedExtension

    /// The mangled name of the opaque type descriptor SwiftUI exports for
    /// `popoverCore(…)` — the declaration the Luma, VMPal and Keyboard
    /// Cowboy interfaces printed with `qd__` replaced by a type of their own.
    package static let popoverCoreDescriptorSymbolName = "$s7SwiftUI4ViewPAAE11popoverCore11isPresented16attachmentAnchor10arrowEdges0F10Detachable7contentQrAA7BindingVySbG_AA017PopoverAttachmentI0OAA4EdgeO3SetVSgSbqd__yctAaBRd__lFQOMQ"

    /// What every shape binds, `.type`-wrapped, by depth: `[[Swift.Int], [Swift.String]]`.
    package static var argumentsByDepth: [[Node]] {
        [[standardLibraryType(named: "Int")], [standardLibraryType(named: "String")]]
    }

    /// The tree to substitute into, `.type`-wrapped.
    package func tree() throws -> Node {
        switch self {
        case .nestedOpaqueTypeDeclaration:
            return Self.typeWrapped(Node.createTransient(kind: .opaqueType, children: [
                try Self.popoverCoreDeclarationReference(),
                Node.createTransient(kind: .index, index: 0),
                Node.createTransient(kind: .typeList, children: [
                    Node.createTransient(kind: .typeList, children: [Self.typeWrapped(Self.genericParameter(depth: 0, index: 0))]),
                    Node.createTransient(kind: .typeList, children: [Self.standardLibraryType(named: "Bool")]),
                ]),
            ]))
        case .localTypeInGenericMethod:
            let signature = Self.typeWrapped(Node.createTransient(kind: .functionType, children: [
                Node.createTransient(kind: .argumentTuple, children: [Self.typeWrapped(Node.createTransient(kind: .tuple, children: [
                    Node.createTransient(kind: .tupleElement, children: [Self.typeWrapped(Self.genericParameter(depth: 0, index: 0))]),
                    Node.createTransient(kind: .tupleElement, children: [Self.typeWrapped(Self.genericParameter(depth: 1, index: 0))]),
                ]))]),
                Node.createTransient(kind: .returnType, children: [Self.typeWrapped(Node.createTransient(kind: .tuple, children: []))]),
            ]))
            let method = Node.createTransient(kind: .function, children: [
                Self.boundOuter(),
                Node.createTransient(kind: .identifier, contents: .text("f")),
                signature,
            ])
            return Self.typeWrapped(Node.createTransient(kind: .structure, children: [
                method,
                Node.createTransient(kind: .localDeclName, children: [
                    Node.createTransient(kind: .number, index: 0),
                    Node.createTransient(kind: .identifier, contents: .text("Local")),
                ]),
            ]))
        case .typeInConstrainedExtension:
            let signature = Node.createTransient(kind: .dependentGenericSignature, children: [
                Node.createTransient(kind: .dependentGenericParamCount, index: 1),
                Node.createTransient(kind: .dependentGenericConformanceRequirement, children: [
                    Self.typeWrapped(Self.genericParameter(depth: 0, index: 0)),
                    Self.typeWrapped(Node.createTransient(kind: .protocol, children: [
                        Node.createTransient(kind: .module, contents: .text("Swift")),
                        Node.createTransient(kind: .identifier, contents: .text("Equatable")),
                    ])),
                ]),
            ])
            return Self.typeWrapped(Node.createTransient(kind: .structure, children: [
                Node.createTransient(kind: .extension, children: [
                    Node.createTransient(kind: .module, contents: .text("Probe")),
                    Self.boundOuter(),
                    signature,
                ]),
                Node.createTransient(kind: .identifier, contents: .text("Inner")),
            ]))
        }
    }

    /// The child-index path from the tree's root to the declaration part
    /// that must come back exactly as it went in.
    package var declarationPath: [Int] {
        switch self {
        case .nestedOpaqueTypeDeclaration: [0, 0]
        case .localTypeInGenericMethod: [0, 0, 2]
        case .typeInConstrainedExtension: [0, 0, 2]
        }
    }

    /// The child-index path from the tree's root to the type argument that
    /// spells `(0, 0)`, which a substitution replaces with `Swift.Int`.
    package var substitutedArgumentPath: [Int] {
        switch self {
        case .nestedOpaqueTypeDeclaration: [0, 2, 0, 0]
        case .localTypeInGenericMethod: [0, 0, 0, 1, 0]
        case .typeInConstrainedExtension: [0, 0, 1, 1, 0]
        }
    }

    /// How the substituted argument prints with `.default`.
    package static let substitutedArgumentText = "Swift.Int"

    // MARK: - Building blocks

    /// `opaqueReturnTypeOf(<popoverCore>)`, read out of SwiftUI's descriptor
    /// symbol: `global → opaqueTypeDescriptor → opaqueReturnTypeOf`.
    package static func popoverCoreDeclarationReference() throws -> Node {
        let symbolNode = try demangleAsNodeTransient(popoverCoreDescriptorSymbolName)
        guard let descriptorNode = symbolNode.firstChild, descriptorNode.kind == .opaqueTypeDescriptor,
              let declarationReference = descriptorNode.firstChild, declarationReference.kind == .opaqueReturnTypeOf
        else { throw UnexpectedDescriptorSymbolShape(description: "\(symbolNode)") }
        return declarationReference
    }

    private struct UnexpectedDescriptorSymbolShape: Error, CustomStringConvertible {
        let description: String
    }

    /// `Probe.Outer<A>` — a bound generic parent spelling `(0, 0)`.
    private static func boundOuter() -> Node {
        Node.createTransient(kind: .boundGenericStructure, children: [
            typeWrapped(Node.createTransient(kind: .structure, children: [
                Node.createTransient(kind: .module, contents: .text("Probe")),
                Node.createTransient(kind: .identifier, contents: .text("Outer")),
            ])),
            Node.createTransient(kind: .typeList, children: [typeWrapped(genericParameter(depth: 0, index: 0))]),
        ])
    }

    package static func genericParameter(depth: UInt64, index: UInt64) -> Node {
        Node.createTransient(kind: .dependentGenericParamType, children: [
            Node.createTransient(kind: .index, index: depth),
            Node.createTransient(kind: .index, index: index),
        ])
    }

    package static func standardLibraryType(named name: String) -> Node {
        typeWrapped(Node.createTransient(kind: .structure, children: [
            Node.createTransient(kind: .module, contents: .text("Swift")),
            Node.createTransient(kind: .identifier, contents: .text(name)),
        ]))
    }

    private static func typeWrapped(_ node: Node) -> Node {
        Node.createTransient(kind: .type, children: [node])
    }
}

extension Node {
    /// The descendant at `path`, one child index per level; `nil` when the
    /// tree has no such position.
    package func descendant(at path: [Int]) -> Node? {
        var currentNode = self
        for childIndex in path {
            guard childIndex >= 0, childIndex < currentNode.children.count else { return nil }
            currentNode = currentNode.children[childIndex]
        }
        return currentNode
    }
}
