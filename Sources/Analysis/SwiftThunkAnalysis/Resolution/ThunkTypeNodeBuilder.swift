import Foundation
import FoundationToolbox
import MachOKit
@_spi(Internals) import MachOAddressResolution
import MachOFoundation
import SwiftSymbols
import MachOSwiftSection
@_spi(Internals) import Demangling
@_spi(Internals) import SwiftInspection
import SwiftObjCInterop

@Loggable(.fileprivate, subsystem: "com.machoswiftsection.swift-thunk-analysis", category: "ThunkTypeNodeBuilder")
fileprivate protocol ThunkTypeNodeBuildingLogging {}

/// Turns what the evaluator computed into a demangling tree.
///
/// Five leaves and one node. A constant metadata address names itself
/// (its exported `…VN` symbol, or the record's descriptor), and so does a
/// metadata symbol a GOT slot binds to (`$sSiN`, `$sytN`). An argument
/// names the thunk owner's generic parameter at that position — the layout
/// the caller supplies says which depth and index the position is — as the
/// same `dependentGenericParamType` node a demangled field type carries, so
/// the existing substitution rewrites it into the concrete argument. A
/// mangled name is demangled. A specialized accessor's symbol is demangled
/// and the type it is the accessor *for* taken. And an accessor applied to
/// arguments becomes the accessor's type bound to them: named the way the
/// runtime names the instantiation when they are one per parameter of the
/// type's whole context — `Outer<Int>.Inner<String>`, an extension context
/// and the type it extends included — and otherwise wrapped in a
/// `boundGeneric*` node per generic level of its declaration chain, the way
/// the demangler itself spells it. An opaque type `swift_getOpaqueTypeMetadata2`
/// yields becomes the `opaqueType` node a mangled reference to it demangles
/// to, so that the argument substitution and the by-name expansion
/// downstream read it as they read the compiler's own references. A
/// function type `swift_getFunctionTypeMetadata*` yields is built the way
/// the runtime names function type metadata, its parameters, result,
/// global actor and thrown error named by the same rules; so is a tuple
/// type `swift_getTupleTypeMetadata*` yields, its elements and labels in
/// order. An associated
/// type `swift_getAssociatedTypeWitness` yields becomes the
/// `dependentMemberType` a mangled `A.Element` demangles to. An
/// Objective-C class `swift_getObjCClassMetadata` yields is named by its
/// runtime name: a Swift class by its mangling or its descriptor, any
/// other under `__C`.
package struct ThunkTypeNodeBuilder: ThunkTypeNodeBuildingLogging {
    package let machO: MachOFile
    package let environment: MachOThunkEnvironment
    package let ownerLayout: AccessorThunkOwnerLayout

    package init(machO: MachOFile, environment: MachOThunkEnvironment, ownerLayout: AccessorThunkOwnerLayout) {
        self.machO = machO
        self.environment = environment
        self.ownerLayout = ownerLayout
    }

    /// A `.type`-enveloped node for `expression`, or `nil` when some part of
    /// it cannot be named.
    package func typeNode(for expression: ThunkTypeExpression) -> Node? {
        switch expression {
        case .argument(let index):
            guard let position = ownerLayout.genericParameterPosition(ofKeyArgumentAt: index) else {
                #log(.info, "argument \(index, privacy: .public) is not one of the owner's generic parameters")
                return nil
            }
            let parameterNode = Node.create(kind: .dependentGenericParamType, children: [
                Node.create(kind: .index, index: UInt64(position.depth)),
                Node.create(kind: .index, index: UInt64(position.index)),
            ])
            return Node.create(kind: .type, children: [parameterNode])
        case .constantMetadata(let address):
            return MetadataNaming.typeNode(forMetadataAt: address, addressSpace: environment.addressSpace, in: machO, owningImage: environment.foreignCacheImage(holding:)).map(enveloped)
        case .bound(let accessorAddress, let typeArguments):
            return boundTypeNode(accessorAddress: accessorAddress, typeArguments: typeArguments)
        case .instantiatedFromMangledName(let argumentAddresses):
            // The V2 helper takes `(cache, mangledNameReference)`; the older
            // one keeps the reference inside the cache variable. Try the last
            // argument first so the cache word is never misread as a
            // reference when a real one was passed.
            for address in argumentAddresses.reversed() {
                if let node = typeNode(forMangledNamePointerAt: address) { return enveloped(node) }
            }
            return nil
        case .namedByAccessorSymbol(let symbolName):
            // `type metadata accessor for T`: T is the answer. The symbol is
            // one the environment already demangled to classify the callee;
            // it is demangled again here rather than carried as a tree so
            // the expression stays a plain value.
            guard let symbolNode = try? demangleAsNodeTransient(symbolName),
                  let accessorNode = symbolNode.first(of: Node.Kind.typeMetadataAccessFunction),
                  let typeNode = accessorNode.firstChild
            else {
                #log(.info, "the accessor symbol \(symbolName, privacy: .public) does not demangle to a type metadata accessor")
                return nil
            }
            return enveloped(typeNode)
        case .opaqueType(let descriptor, let ordinal, let typeArguments):
            return opaqueTypeNode(descriptor: descriptor, ordinal: ordinal, typeArguments: typeArguments)
        case .namedByMetadataSymbol(let symbolName):
            guard let node = Self.typeNode(forMetadataSymbolNamed: symbolName) else {
                #log(.info, "the metadata symbol \(symbolName, privacy: .public) does not demangle to type metadata")
                return nil
            }
            return node
        case .function(let functionType):
            return Self.functionTypeNode(for: functionType, typeNode: typeNode(for:))
        case .associatedType(let base, let descriptor):
            return Self.associatedTypeNode(memberOf: base, descriptor: descriptor, typeNode: typeNode(for:))
        case .tuple(let elements):
            return Self.tupleTypeNode(for: elements, typeNode: typeNode(for:))
        case .objCClass(let runtimeName):
            return Self.objCClassTypeNode(forRuntimeName: runtimeName, in: machO)
        }
    }

    // MARK: - Objective-C classes

    /// The class `swift_getObjCClassMetadata` wraps, as the node a mangled
    /// reference to it demangles to, in a `.type` envelope: a Swift class
    /// by its runtime name — `_TtC…`, or the `$s…` spelling a nested or
    /// generic context gets — or, renamed with `@objc(Name)`, through the
    /// class descriptor `machO` pairs with that name
    /// (`ObjCRuntimeNames.classNode(forRuntimeName:in:)`, which falls back
    /// to `SwiftClassObjectIndex` on a miss), never as a `__C` class of
    /// that spelling; any other in `__C` under the name the Objective-C
    /// runtime knows it by, as the compiler mangles an imported class
    /// (`So8NSObjectC`). `nil` for an empty name.
    package static func objCClassTypeNode(forRuntimeName runtimeName: String, in machO: MachOFile) -> Node? {
        guard !runtimeName.isEmpty else { return nil }
        let classNode = ObjCRuntimeNames.classNode(forRuntimeName: runtimeName, in: machO)
        return Node.createTransient(kind: .type, children: [classNode])
    }

    // MARK: - Tuple types

    /// The node of a tuple type, shaped as the runtime shapes it from tuple
    /// type metadata (`_swift_buildDemanglingForMetadata`) — which is also
    /// what the demangler reads from the type's mangling — in a `.type`
    /// envelope: `tuple(tupleElement(tupleElementName?, type(<element>))…)`,
    /// the name only for an element with a label. `nil` when an element
    /// cannot be named.
    ///
    /// `typeNode` names the elements: the builder's own ``typeNode(for:)``,
    /// or a table in a test.
    package static func tupleTypeNode(
        for elements: [ThunkTypeExpression.TupleElement],
        typeNode: (ThunkTypeExpression) -> Node?
    ) -> Node? {
        var elementNodes: [Node] = []
        for element in elements {
            guard let elementTypeNode = typeNode(element.type).flatMap(unenveloped) else { return nil }
            var elementChildren: [Node] = []
            if let label = element.label {
                elementChildren.append(Node.createTransient(kind: .tupleElementName, text: label))
            }
            elementChildren.append(Node.createTransient(kind: .type, children: [elementTypeNode]))
            elementNodes.append(Node.createTransient(kind: .tupleElement, children: elementChildren))
        }
        return Node.createTransient(kind: .type, children: [
            Node.createTransient(kind: .tuple, children: elementNodes),
        ])
    }

    // MARK: - Associated types

    /// The member `swift_getAssociatedTypeWitness` yields, as the node the
    /// demangler reads from the compiler's mangling of it:
    /// `dependentMemberType(type(<base>), dependentAssociatedTypeRef(identifier))`
    /// in a `.type` envelope — `A.Element`, `A.Inner.Leaf`. The member's
    /// name comes from the descriptor's symbol. The reference carries no
    /// protocol, as the compiler mangles it when the base conforms to one
    /// protocol declaring the name (`7ElementQz`); the evaluator already
    /// required the descriptor to be of the witness table's protocol.
    ///
    /// `typeNode` names the base: the builder's own ``typeNode(for:)``, or
    /// a table in a test. `nil` when the base cannot be named or the
    /// symbol is no associated type descriptor.
    package static func associatedTypeNode(
        memberOf base: ThunkTypeExpression,
        descriptor: ThunkTypeExpression.AssociatedTypeDescriptorReference,
        typeNode: (ThunkTypeExpression) -> Node?
    ) -> Node? {
        guard let member = ProtocolDescriptorSymbols.associatedType(ofDescriptorNamed: descriptor.symbolName),
              let baseNode = typeNode(base)
        else { return nil }
        let baseTypeNode = baseNode.kind == .type ? baseNode : Node.createTransient(kind: .type, children: [baseNode])
        return Node.createTransient(kind: .type, children: [
            Node.createTransient(kind: .dependentMemberType, children: [
                baseTypeNode,
                Node.createTransient(kind: .dependentAssociatedTypeRef, children: [
                    Node.createTransient(kind: .identifier, text: member.name),
                ]),
            ]),
        ])
    }

    /// The type a metadata symbol is the metadata of — `global →
    /// typeMetadata → type` — in a `.type` envelope, with or without the
    /// symbol table's leading underscore. Demangled transiently, as the
    /// accessor symbol is.
    package static func typeNode(forMetadataSymbolNamed symbolName: String) -> Node? {
        guard let symbolNode = try? demangleAsNodeTransient(symbolName),
              symbolNode.kind == .global,
              let metadataNode = symbolNode.firstChild, metadataNode.kind == .typeMetadata,
              let typeNode = metadataNode.firstChild
        else { return nil }
        return typeNode.kind == .type ? typeNode : Node.createTransient(kind: .type, children: [typeNode])
    }

    // MARK: - Function types

    /// The node of a function type, shaped as the runtime shapes it from
    /// function type metadata (`_swift_buildDemanglingForMetadata`) — which
    /// is also what the demangler reads from the type's mangling — in a
    /// `.type` envelope; `nil` when a parameter, the result, the global
    /// actor or the thrown error cannot be named.
    ///
    /// `typeNode` names the types inside it: the builder's own
    /// ``typeNode(for:)``, or a table in a test.
    ///
    /// The shape, outermost first: the convention picks the node kind; its
    /// children are a `sending` result, the isolation, the throws
    /// annotation, `@Sendable`, `async`, the parameters and the result, in
    /// that order. Each parameter's type is wrapped by its ownership, then
    /// `isolated`, then `sending` — `@autoclosure` leaves no mark, as it
    /// leaves none in the runtime's name. A single parameter that is not
    /// variadic and not itself a tuple is the parameter list on its own;
    /// any other list is a tuple of the parameters.
    package static func functionTypeNode(
        for functionType: ThunkTypeExpression.FunctionType,
        typeNode: (ThunkTypeExpression) -> Node?
    ) -> Node? {
        let functionKind: Node.Kind
        switch functionType.representation {
        case .swift(let isEscaping): functionKind = isEscaping ? .functionType : .noEscapeFunctionType
        case .block: functionKind = .objCBlock
        case .thin: functionKind = .thinFunctionType
        case .cFunctionPointer: functionKind = .cFunctionPointer
        }

        var parameterNodes: [(node: Node, isVariadic: Bool)] = []
        for parameter in functionType.parameters {
            guard let parameterTypeNode = typeNode(parameter.type).flatMap(unenveloped) else { return nil }
            var parameterNode = parameterTypeNode
            func wrap(in kind: Node.Kind) {
                parameterNode = Node.createTransient(kind: kind, children: [parameterNode])
            }
            switch parameter.ownership {
            case .default: break
            case .inOut: wrap(in: .inOut)
            case .shared: wrap(in: .shared)
            case .owned: wrap(in: .owned)
            }
            if parameter.isIsolated { wrap(in: .isolated) }
            if parameter.isSending { wrap(in: .sending) }
            parameterNodes.append((node: parameterNode, isVariadic: parameter.isVariadic))
        }

        let parameterListNode: Node
        if parameterNodes.count == 1, let onlyParameter = parameterNodes.first, !onlyParameter.isVariadic, onlyParameter.node.kind != .tuple {
            parameterListNode = onlyParameter.node
        } else {
            parameterListNode = Node.createTransient(kind: .tuple, children: parameterNodes.map { parameter in
                var elementChildren: [Node] = []
                if parameter.isVariadic {
                    elementChildren.append(Node.createTransient(kind: .variadicMarker))
                }
                elementChildren.append(Node.createTransient(kind: .type, children: [parameter.node]))
                return Node.createTransient(kind: .tupleElement, children: elementChildren)
            })
        }

        guard let resultNode = typeNode(functionType.result).flatMap(unenveloped) else { return nil }

        var functionChildren: [Node] = []
        if functionType.hasSendingResult {
            functionChildren.append(Node.createTransient(kind: .sendingResultFunctionType))
        }
        switch functionType.isolation {
        case .nonisolated:
            break
        case .globalActor(let globalActor):
            guard let globalActorNode = typeNode(globalActor).flatMap(unenveloped) else { return nil }
            functionChildren.append(Node.createTransient(kind: .globalActorFunctionType, children: [globalActorNode]))
        case .isolatedAny:
            functionChildren.append(Node.createTransient(kind: .isolatedAnyFunctionType))
        case .nonisolatedNonsending:
            functionChildren.append(Node.createTransient(kind: .nonIsolatedCallerFunctionType))
        }
        switch functionType.throwing {
        case .nonthrowing:
            break
        case .untyped:
            functionChildren.append(Node.createTransient(kind: .throwsAnnotation))
        case .typed(let thrownError):
            guard let thrownErrorNode = typeNode(thrownError).flatMap(unenveloped) else { return nil }
            functionChildren.append(Node.createTransient(kind: .typedThrowsAnnotation, children: [thrownErrorNode]))
        }
        if functionType.isSendable {
            functionChildren.append(Node.createTransient(kind: .concurrentFunctionType))
        }
        if functionType.isAsync {
            functionChildren.append(Node.createTransient(kind: .asyncAnnotation))
        }
        functionChildren.append(Node.createTransient(kind: .argumentTuple, children: [
            Node.createTransient(kind: .type, children: [parameterListNode]),
        ]))
        functionChildren.append(Node.createTransient(kind: .returnType, children: [
            Node.createTransient(kind: .type, children: [resultNode]),
        ]))
        return Node.createTransient(kind: .type, children: [
            Node.createTransient(kind: functionKind, children: functionChildren),
        ])
    }

    /// The type inside a `.type` envelope; the node itself when it has
    /// none, `nil` when the envelope is empty.
    private static func unenveloped(_ node: Node) -> Node? {
        node.kind == .type ? node.firstChild : node
    }

    // MARK: - Opaque types

    /// One argument list of a reference to an opaque type, as the mangler
    /// writes it: one per declaration around the opaque result, outermost
    /// first, each holding the arguments of the parameters that declaration
    /// declares — none for one that declares no parameter.
    private enum OpaqueReferenceLevel {
        /// A declaration that declares `count` parameters: a protocol its
        /// `Self`, a generic function or subscript its own.
        case declaringParameters(count: Int)
        /// A declaration that declares none: a property, a function or
        /// subscript that is not generic.
        case declaringNone
        /// A struct, enum or class, whose mangling does not say whether it
        /// declares parameters; the descriptor's depths decide.
        case nominalTypeOfUndeclaredGenericity
    }

    /// The opaque type a `swift_getOpaqueTypeMetadata2` call yields, as the
    /// very node the demangler reads from a mangled reference to it:
    /// `opaqueType(<name>, index(<ordinal>), typeList(<one typeList per
    /// declaration around the result>))` in a `.type` envelope.
    ///
    /// The name is what the reference would carry. A descriptor the thunk's
    /// GOT slot binds to by name is `opaqueReturnTypeOf(<declaration>)`, read
    /// from that name — what the demangler builds for a by-name reference
    /// and for an indirect symbolic reference to a bound descriptor alike —
    /// and so is a descriptor at an address in another image of the cache,
    /// read from the name that image exports it under: a symbolic reference
    /// indexes the image it is read in, and an index into another would
    /// name whatever lies at that offset here. A descriptor in this image is
    /// the `opaqueTypeDescriptorSymbolicReference` a direct symbolic
    /// reference to it reads as.
    ///
    /// The thunk passes the arguments flat; the mangler writes them in one
    /// list per declaration around the opaque result, an empty one for a
    /// declaration that declares no parameter
    /// (`ASTMangler::appendBoundGenericArgs`), and the declaration chain is
    /// what says where those empty lists go. The descriptor's depths, less
    /// its last — the opaque result types, which the caller does not pass —
    /// say how many arguments each declaring level takes.
    ///
    /// `nil` — the reader then leaves the placeholder — whenever that cannot
    /// be told for certain: a descriptor in another image of the cache that
    /// the image does not export, one whose depths or declaration cannot be
    /// read, a declaration chain this
    /// does not model (a local declaration), a parameter the caller does not
    /// pass one type for, or arguments that do not match the depths. A real
    /// but wrong type would be worse than none.
    private func opaqueTypeNode(descriptor reference: ThunkTypeExpression.OpaqueTypeDescriptorReference, ordinal: Int, typeArguments: [ThunkTypeExpression]) -> Node? {
        guard let origin = environment.opaqueTypeDescriptorOrigin(of: reference) else {
            #log(.info, "the opaque type descriptor \(String(describing: reference), privacy: .public) is not one this image can read")
            return nil
        }
        guard let ordinalIndex = UInt64(exactly: ordinal) else { return nil }

        let descriptorSymbolName: String?
        switch reference {
        case .boundSymbol(let name): descriptorSymbolName = name
        case .address: descriptorSymbolName = origin.exportedSymbolName
        }
        let nameNode: Node
        let declarationNode: Node
        if let name = descriptorSymbolName {
            guard let returnTypeOfNode = Self.opaqueReturnTypeOfNode(ofDescriptorSymbolNamed: name),
                  let declaration = returnTypeOfNode.firstChild
            else {
                #log(.info, "the descriptor name \(name, privacy: .public) does not demangle to an opaque type descriptor")
                return nil
            }
            nameNode = returnTypeOfNode
            declarationNode = declaration
        } else {
            guard let referenceIndex = try? SymbolicDemangler.opaqueTypeDescriptorReferenceIndex(forDescriptorAt: origin.descriptorOffset, in: origin.machO.context),
                  let declaration = Self.namingDeclarationNode(ofDescriptorAt: origin.descriptorOffset, in: origin.machO)
            else {
                #log(.info, "the opaque type descriptor at \(origin.descriptorOffset, privacy: .public) names no declaration")
                return nil
            }
            nameNode = Node.createTransient(kind: .opaqueTypeDescriptorSymbolicReference, index: referenceIndex)
            declarationNode = declaration
        }

        guard let parameterCountsByDepth = declarationParameterCountsByDepth(ofDescriptorAt: origin.descriptorOffset, in: origin.machO) else { return nil }
        guard typeArguments.count == parameterCountsByDepth.reduce(0, +) else {
            #log(.info, "the opaque type descriptor at \(origin.descriptorOffset, privacy: .public) takes \(parameterCountsByDepth.reduce(0, +), privacy: .public) type arguments, \(typeArguments.count, privacy: .public) were passed")
            return nil
        }
        var argumentNodes: [Node] = []
        for typeArgument in typeArguments {
            guard let argumentNode = typeNode(for: typeArgument) else { return nil }
            argumentNodes.append(argumentNode)
        }
        guard let levels = Self.opaqueReferenceLevels(ofNamingDeclaration: declarationNode),
              let argumentLists = Self.argumentLists(for: levels, parameterCountsByDepth: parameterCountsByDepth, arguments: argumentNodes)
        else {
            #log(.info, "the arguments of the opaque type descriptor at \(origin.descriptorOffset, privacy: .public) cannot be placed on its declaration's levels")
            return nil
        }
        return Node.createTransient(kind: .type, children: [
            Node.createTransient(kind: .opaqueType, children: [
                nameNode,
                Node.createTransient(kind: .index, index: ordinalIndex),
                Node.createTransient(kind: .typeList, children: argumentLists.map { Node.createTransient(kind: .typeList, children: $0) }),
            ]),
        ])
    }

    /// How many arguments the caller passes per depth of the declaration the
    /// opaque type descriptor at `descriptorOffset` belongs to: the
    /// descriptor's depths less the last, the opaque result types'. `nil`
    /// when the depths cannot be told or a parameter of the declaration is
    /// not one the caller passes one type for — a pack, or one a same-type
    /// requirement fixes — since the flat arguments then no longer line up
    /// with the parameters a reference spells.
    private func declarationParameterCountsByDepth(ofDescriptorAt descriptorOffset: Int, in image: MachOFile) -> [Int]? {
        do {
            let wrapper: ContextDescriptorWrapper = try ContextDescriptorWrapper.resolve(at: descriptorOffset, in: image.context)
            guard let descriptor = wrapper.opaqueTypeDescriptor else { return nil }
            guard let genericContext = try wrapper.genericContext(in: image.context) else { return [] }
            guard let depthLayout = GenericParameterDepthLayout.make(forOpaqueType: descriptor, genericContext: genericContext, in: image.context),
                  let opaqueParameterCount = depthLayout.parameterCountsByDepth.last,
                  opaqueParameterCount <= genericContext.parameters.count
            else {
                #log(.info, "the depths of the opaque type descriptor at \(descriptorOffset, privacy: .public) in \(image.imagePath, privacy: .public) cannot be told")
                return nil
            }
            guard genericContext.parameters.dropLast(opaqueParameterCount).allSatisfy({ $0.hasKeyArgument && $0.kind == .type }) else {
                #log(.info, "the opaque type descriptor at \(descriptorOffset, privacy: .public) has a parameter the caller passes no one type for")
                return nil
            }
            return Array(depthLayout.parameterCountsByDepth.dropLast())
        } catch {
            #log(.info, "could not read the opaque type descriptor at \(descriptorOffset, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// The `opaqueReturnTypeOf` node an opaque type descriptor's symbol
    /// names — `global → opaqueTypeDescriptor → opaqueReturnTypeOf` — with
    /// or without the symbol table's leading underscore.
    private static func opaqueReturnTypeOfNode(ofDescriptorSymbolNamed name: String) -> Node? {
        guard let symbolNode = try? demangleAsNodeTransient(name) else { return nil }
        let entityNode = symbolNode.kind == .global ? symbolNode.firstChild : symbolNode
        guard let entityNode, entityNode.kind == .opaqueTypeDescriptor,
              let returnTypeOfNode = entityNode.firstChild, returnTypeOfNode.kind == .opaqueReturnTypeOf
        else { return nil }
        return returnTypeOfNode
    }

    /// The declaration whose `some` result the descriptor at `offset` is:
    /// from the descriptor's own symbol, and in a stripped image from its
    /// context chain, which names a function through the function's
    /// anonymous context. A chain that reaches the module directly names no
    /// declaration (`nil`).
    private static func namingDeclarationNode(ofDescriptorAt offset: Int, in image: MachOFile) -> Node? {
        if let symbols = image.symbols(offset: offset) {
            for symbol in symbols {
                if let declaration = opaqueReturnTypeOfNode(ofDescriptorSymbolNamed: symbol.name)?.firstChild {
                    return declaration
                }
            }
        }
        guard let wrapper = try? ContextDescriptorWrapper.resolve(at: offset, in: image.context) as ContextDescriptorWrapper,
              let contextNode = try? SymbolicDemangler.demangleContext(for: wrapper, in: image.context),
              contextNode.kind == .opaqueReturnTypeOf,
              var declaration = contextNode.firstChild
        else { return nil }
        if declaration.kind == .global, let entity = declaration.firstChild {
            declaration = entity
        }
        return declaration.kind == .module ? nil : declaration
    }

    /// The argument lists a reference to the opaque result of
    /// `declarationNode` spells, outermost first: those of the declaration's
    /// context, then the declaration's own, standing in for the opaque type
    /// itself, whose own parameters a reference never spells. `nil` for a
    /// declaration or context this does not model.
    private static func opaqueReferenceLevels(ofNamingDeclaration declarationNode: Node) -> [OpaqueReferenceLevel]? {
        var declaration = declarationNode
        if declaration.kind == .static, let member = declaration.firstChild {
            declaration = member
        }
        let ownLevel: OpaqueReferenceLevel
        switch declaration.kind {
        case .variable:
            ownLevel = .declaringNone
        case .function, .subscript:
            let ownParameterCount = ownGenericParameterCount(of: declaration)
            ownLevel = ownParameterCount > 0 ? .declaringParameters(count: ownParameterCount) : .declaringNone
        default:
            return nil
        }
        guard let contextNode = declaration.firstChild, let contextLevels = levels(ofDeclarationContext: contextNode) else { return nil }
        return contextLevels + [ownLevel]
    }

    /// The parameters a function or subscript declares itself: the counts its
    /// generic signature opens, which the mangler writes relative to the
    /// context's. Read from the declaration's own `type` child — never a
    /// search of its subtree, which would reach a closure parameter's
    /// signature or the context's.
    private static func ownGenericParameterCount(of declaration: Node) -> Int {
        guard let typeNode = declaration.children.first(where: { $0.kind == .type }),
              let genericTypeNode = typeNode.firstChild, genericTypeNode.kind == .dependentGenericType,
              let signatureNode = genericTypeNode.firstChild, signatureNode.kind == .dependentGenericSignature
        else { return 0 }
        return signatureNode.children.reduce(0) { count, child in
            child.kind == .dependentGenericParamCount ? count + Int(child.index ?? 0) : count
        }
    }

    /// The levels a declaration context contributes, outermost first. An
    /// extension contributes its extended type's — the mangler stands the
    /// type in for it and walks the type's own parents, not the extension's
    /// module.
    private static func levels(ofDeclarationContext contextNode: Node) -> [OpaqueReferenceLevel]? {
        var context = contextNode
        if context.kind == .type, let wrapped = context.firstChild {
            context = wrapped
        }
        switch context.kind {
        case .module:
            return []
        case .extension:
            guard let extendedTypeNode = context[safeChild: 1] else { return nil }
            return levels(ofDeclarationContext: extendedTypeNode)
        case .protocol, .structure, .enum, .class, .otherNominalType:
            guard let parentNode = context.firstChild, let parentLevels = levels(ofDeclarationContext: parentNode) else { return nil }
            let ownLevel: OpaqueReferenceLevel = context.kind == .protocol ? .declaringParameters(count: 1) : .nominalTypeOfUndeclaredGenericity
            return parentLevels + [ownLevel]
        default:
            return nil
        }
    }

    /// `arguments`, flat and in the descriptor's order, placed on `levels`.
    ///
    /// Each declaring level takes the next depth. Whether a struct, enum or
    /// class declares parameters is told by counting: when the depths left
    /// over by the levels known to declare are none, none of them does; when
    /// there are exactly as many as such types, each does. Anything between
    /// (`Outer<A>.Inner.body` against `Outer.Inner<A>.body`) cannot be told
    /// from these alone, and is `nil`, as is a level whose own parameter
    /// count disagrees with its depth.
    private static func argumentLists(for levels: [OpaqueReferenceLevel], parameterCountsByDepth: [Int], arguments: [Node]) -> [[Node]]? {
        let declaringLevelCount = levels.count { level in
            if case .declaringParameters = level { true } else { false }
        }
        let undeclaredGenericityCount = levels.count { level in
            if case .nominalTypeOfUndeclaredGenericity = level { true } else { false }
        }
        let depthsLeftOver = parameterCountsByDepth.count - declaringLevelCount
        let nominalTypesDeclare: Bool
        if depthsLeftOver == 0 {
            nominalTypesDeclare = false
        } else if depthsLeftOver == undeclaredGenericityCount {
            nominalTypesDeclare = true
        } else {
            return nil
        }

        var argumentLists: [[Node]] = []
        var depth = 0
        var argumentStart = arguments.startIndex
        for level in levels {
            let expectedCount: Int?
            switch level {
            case .declaringNone:
                argumentLists.append([])
                continue
            case .nominalTypeOfUndeclaredGenericity where !nominalTypesDeclare:
                argumentLists.append([])
                continue
            case .nominalTypeOfUndeclaredGenericity:
                expectedCount = nil
            case .declaringParameters(let count):
                expectedCount = count
            }
            guard parameterCountsByDepth.indices.contains(depth) else { return nil }
            let count = parameterCountsByDepth[depth]
            if let expectedCount, expectedCount != count { return nil }
            guard argumentStart + count <= arguments.endIndex else { return nil }
            argumentLists.append(Array(arguments[argumentStart ..< argumentStart + count]))
            argumentStart += count
            depth += 1
        }
        guard depth == parameterCountsByDepth.count, argumentStart == arguments.endIndex else { return nil }
        return argumentLists
    }

    // MARK: - Bound generics

    private static let nominalKinds: Set<Node.Kind> = [.structure, .enum, .class, .otherNominalType, .typeAlias]

    private static func boundKind(for kind: Node.Kind) -> Node.Kind? {
        switch kind {
        case .structure: .boundGenericStructure
        case .enum: .boundGenericEnum
        case .class: .boundGenericClass
        case .otherNominalType: .boundGenericOtherNominalType
        case .typeAlias: .boundGenericTypeAlias
        default: nil
        }
    }

    /// The accessor's type bound to the arguments the thunk passed it.
    ///
    /// When every parameter of the type's whole generic context takes a key
    /// argument, the arguments are one per parameter: grouped by
    /// `GenericParameterDepthLayout`, they name the instantiation the way the
    /// runtime does (`SymbolicDemangler.instantiatedTypeNode`). Both count
    /// what the walk of the type contexts below misses — the parameters an
    /// extension context brings (`extension Outer where A: Hashable { struct
    /// Inner<B> }` takes `A` and `B`), which left such a type unnamed, its
    /// field `accessor function at …`.
    ///
    /// Otherwise the walk of the type contexts binds each level's own key
    /// parameters. It is what names a type in a same-type-constrained
    /// extension — `extension Outer where A == Int { struct Inner<B> }`
    /// receives the argument of `B` alone and reads
    /// `Outer< where A == Swift.Int>.Inner<…>` — since an extension's
    /// parameters are no type level of the walk.
    private func boundTypeNode(accessorAddress: UInt64, typeArguments: [ThunkTypeExpression]) -> Node? {
        guard let origin = environment.accessorOriginsByAddress[accessorAddress] else { return nil }
        do {
            let descriptor: ContextDescriptorWrapper = try ContextDescriptorWrapper.resolve(at: origin.descriptorOffset, in: origin.machO.context)
            var argumentNodes: [Node] = []
            for typeArgument in typeArguments {
                guard let argumentNode = typeNode(for: typeArgument) else { return nil }
                argumentNodes.append(argumentNode)
            }
            if let typeDescriptor = descriptor.typeContextDescriptorWrapper,
               let genericContext = try typeDescriptor.genericContext(in: origin.machO.context),
               genericContext.parameters.allSatisfy(\.hasKeyArgument) {
                let depthLayout = GenericParameterDepthLayout.make(for: genericContext, ownedBy: descriptor, in: origin.machO.context)
                guard let argumentsByDepth = depthLayout.grouped(argumentNodes) else {
                    #log(.info, "accessor at 0x\(String(accessorAddress, radix: 16), privacy: .public) takes \(depthLayout.parameterCount, privacy: .public) type arguments, \(argumentNodes.count, privacy: .public) were named")
                    return nil
                }
                return enveloped(try SymbolicDemangler.instantiatedTypeNode(for: typeDescriptor, binding: GenericArgumentBinding(argumentsByDepth: argumentsByDepth), in: origin.machO.context))
            }
            let unboundNode = try SymbolicDemangler.demangleContext(for: descriptor, in: origin.machO.context)
            guard let keyParameterCountsByLevel = try keyParameterCountsByNominalLevel(of: descriptor, in: origin.machO) else { return nil }
            guard keyParameterCountsByLevel.reduce(0, +) == argumentNodes.count else {
                #log(.info, "accessor at 0x\(String(accessorAddress, radix: 16), privacy: .public) takes \(keyParameterCountsByLevel.reduce(0, +), privacy: .public) type arguments, \(argumentNodes.count, privacy: .public) were named")
                return nil
            }
            let nominalNode = unboundNode.kind == .type ? unboundNode.firstChild : unboundNode
            guard let nominalNode,
                  let boundNode = bound(nominalNode, keyParameterCountsByLevel: keyParameterCountsByLevel[...], arguments: argumentNodes[...])
            else { return nil }
            return enveloped(boundNode)
        } catch {
            #log(.info, "could not name the accessor at 0x\(String(accessorAddress, radix: 16), privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// One entry per *type* context on the declaration chain, outermost
    /// first: how many key generic parameters that level itself declares.
    ///
    /// Answers `nil` for a chain some parameter of which takes no key
    /// argument (a same-type-constrained parameter the runtime derives
    /// rather than receives): the accessor's arguments then no longer line
    /// up one-to-one with the parameters a bound node must spell, and
    /// spelling only the received ones would print a real, wrong type.
    private func keyParameterCountsByNominalLevel(of descriptor: ContextDescriptorWrapper, in image: MachOFile) throws -> [Int]? {
        var countsInnermostFirst: [Int] = []
        var current: ContextDescriptorWrapper? = descriptor
        while let context = current {
            if case .type = context {
                let genericContext = try context.genericContext(in: image.context)
                let ownParameters = genericContext?.currentParameters ?? []
                guard ownParameters.allSatisfy(\.hasKeyArgument) else { return nil }
                countsInnermostFirst.append(ownParameters.count)
            }
            current = try context.parent(in: image.context)?.resolved
        }
        return countsInnermostFirst.reversed()
    }

    /// Wraps `node`'s nominal chain in `boundGeneric*` nodes level by level,
    /// innermost last, spelling the parent the way the demangler does: a
    /// bound parent sits inside a `.type` envelope, an unbound one stands
    /// bare.
    private func bound(_ node: Node, keyParameterCountsByLevel: ArraySlice<Int>, arguments: ArraySlice<Node>) -> Node? {
        guard Self.nominalKinds.contains(node.kind), let ownCount = keyParameterCountsByLevel.last else {
            return arguments.isEmpty && keyParameterCountsByLevel.allSatisfy({ $0 == 0 }) ? node : nil
        }
        let ownArguments = arguments.suffix(ownCount)
        let parentArguments = arguments.dropLast(ownCount)
        let parentCounts = keyParameterCountsByLevel.dropLast()

        var children = Array(node.children)
        if let parentSlot = children.first {
            let parentNominal: Node? = parentSlot.kind == .type ? parentSlot.firstChild : parentSlot
            if let parentNominal, Self.nominalKinds.contains(parentNominal.kind) {
                guard let boundParent = bound(parentNominal, keyParameterCountsByLevel: parentCounts, arguments: parentArguments) else { return nil }
                let parentIsBound = Self.boundKind(for: parentNominal.kind) == boundParent.kind
                children[0] = parentIsBound || parentSlot.kind == .type ? Node.create(kind: .type, children: [boundParent]) : boundParent
            } else {
                guard parentArguments.isEmpty, parentCounts.allSatisfy({ $0 == 0 }) else { return nil }
            }
        }
        let rebuilt = Node.create(kind: node.kind, children: children)
        guard ownCount > 0 else { return rebuilt }
        guard let boundKind = Self.boundKind(for: node.kind) else { return nil }
        return Node.create(kind: boundKind, children: [
            Node.create(kind: .type, children: [rebuilt]),
            Node.create(kind: .typeList, children: Array(ownArguments)),
        ])
    }

    // MARK: - Mangled names

    private func typeNode(forMangledNamePointerAt address: UInt64) -> Node? {
        guard let offset = environment.addressSpace.offset(forAddress: address) else { return nil }
        do {
            let pointer: RelativeDirectPointer<MangledName> = try machO.readElement(offset: offset)
            guard pointer.isValid else { return nil }
            let mangledName = try pointer.resolve(at: offset, in: machO.context)
            return try SymbolicDemangler.demangleType(for: mangledName, in: machO.context)
        } catch {
            return nil
        }
    }

    private func enveloped(_ node: Node) -> Node {
        node.kind == .type ? node : Node.create(kind: .type, children: [node])
    }
}

/// Names a metadata record: its exported `…VN` symbol first, then the
/// record's own descriptor.
package enum MetadataNaming {
    /// The type of the metadata record at `address`, named in the image it
    /// lies in.
    ///
    /// A cache image's thunk can return metadata another image of the cache
    /// holds — its GOT slot holds the address dyld bound — so an address
    /// outside this image is named in the image `owningImage` answers for
    /// it: by a name that image exports at the address, then by the record
    /// read in that image. Not through that image's symbol index, which
    /// SwiftUI takes seconds to build: the slot was bound to an exported
    /// name, and the export table is built once per image and shared with
    /// the opaque type descriptors' naming. When no image is found the
    /// address is read through `machO`, as it was before there was a way to
    /// find one: a cache image's reader takes offsets from the shared
    /// region's start and reaches every image's bytes, so a value type's
    /// record still names it, while a class — whose record carries no
    /// descriptor where this naming reads one — goes unnamed.
    package static func typeNode(
        forMetadataAt address: UInt64,
        addressSpace: ImageAddressSpace,
        in machO: MachOFile,
        owningImage: ((UInt64) -> MachOFile?)? = nil
    ) -> Node? {
        if let owningImage, !addressSpace.containsAddress(address), let image = owningImage(address) {
            for symbolName in MachOThunkEnvironment.exportedSymbolNames(atAddress: address, in: image) {
                if let node = ThunkTypeNodeBuilder.typeNode(forMetadataSymbolNamed: symbolName) { return node }
            }
            guard let offset = ImageAddressSpace(of: image).offset(forAddress: address) else { return nil }
            return typeNodeFromMetadataRecord(atOffset: offset, in: image)
        }
        guard let offset = addressSpace.offset(forAddress: address) else { return nil }
        // The metadata symbol first: `…VN` is an *exported* symbol, so it
        // survives the stripping that removes the thunk's own
        // `_get_type_metadata …` symbol, and it carries the complete
        // mangled type. Measured on SwiftUI: one of
        // `ResolvedMenuStyle.Body`'s two candidates is named this way.
        if let node = typeNodeFromMetadataSymbol(atOffset: offset, in: machO) { return node }
        // Otherwise go through the record: a nominal type's metadata
        // stores its context descriptor in the word after the kind.
        return typeNodeFromMetadataRecord(atOffset: offset, in: machO)
    }

    private static func typeNodeFromMetadataSymbol(atOffset offset: Int, in machO: MachOFile) -> Node? {
        guard let symbols = machO.symbols(offset: offset) else { return nil }
        for symbol in symbols {
            // The one name, not `SymbolicDemangler.demangleSymbol(for:in:)`:
            // that asks the image's demangled index, which its first question
            // builds by demangling every name of the image — two seconds for
            // SwiftUI, to name one constant.
            guard let symbolNode = try? demangleAsNodeTransient(symbol.name) else { continue }
            // `…VN` demangles to a `typeMetadata` node wrapping the type.
            guard let metadataNode = symbolNode.first(of: Node.Kind.typeMetadata),
                  let typeNode = metadataNode.firstChild
            else { continue }
            return typeNode
        }
        return nil
    }

    /// Names a nominal type from its metadata record's context descriptor.
    ///
    /// Deliberately **not** through `ValueMetadataProtocol.descriptor(in:)`.
    /// That goes `Pointer.resolve(in:)` → `MachORepresentableWithCache.resolveOffset(at:)`
    /// → `fileOffset(of:)`, which for a shared-cache image answers in the file
    /// accounting while every subsequent read expects the section accounting —
    /// the two differ by a constant and the read fails `offsetOutOfBounds`
    /// (measured on SwiftUI for *both* of `ResolvedMenuStyle.Body`'s
    /// candidates). That is a pre-existing gap in reading absolute pointers
    /// offline, not something this module introduced; the ABI model's own
    /// reads go through *relative* pointers, which are pure arithmetic inside
    /// one accounting and so never hit it.
    ///
    /// `resolveRebasedPointer(fileOffset:)` sidesteps it: for a cache image it
    /// answers in the accounting the rest of the read path uses. For a standalone
    /// file it answers the target's address, which the segments convert: the
    /// distance from the image's start that `resolveRebase(fileOffset:)` answers is
    /// no place in the file once zero-filled memory lies in between.
    private static func typeNodeFromMetadataRecord(atOffset offset: Int, in machO: MachOFile) -> Node? {
        do {
            let kind: StoredPointer = try machO.readElement(offset: offset)
            // A word wider than a kind — any pointer, so any address that is
            // no value metadata — is no metadata record; narrowing it with
            // `numericCast` trapped (2026-12-04 codebase audit, finding 11).
            guard let kindValue = UInt32(exactly: kind),
                  let metadataKind = MetadataKind(rawValue: kindValue),
                  metadataKind == .struct || metadataKind == .enum || metadataKind == .optional
            else {
                // A class's descriptor sits at a different offset and a
                // non-nominal metadata record has none at all; naming either
                // from this layout would read an unrelated word as a pointer.
                return nil
            }
            let descriptorFieldOffset = offset + StructMetadata.descriptorOffset
            // A target carrying the top bit — a Swift string object's
            // pointer has it — is answered as an offset of 2^63 or more,
            // which no descriptor lies at and `Int(_:)` traps on.
            guard let descriptorTarget = machO.resolveRebasedPointer(fileOffset: descriptorFieldOffset),
                  Int(exactly: descriptorTarget) != nil
            else { return nil }
            // A cache image's offset is not to be taken for an address: a cache is
            // larger than the address it starts at, so the two overlap.
            let descriptorOffset = machO.isLoadedFromDyldCache ? Int(descriptorTarget) : machO.resolveOffset(at: descriptorTarget)
            // Annotated because `ContextDescriptorWrapper` vends both a
            // `Self`- and a `Self?`-returning `resolve(at:in:)`.
            let descriptor: ContextDescriptorWrapper = try ContextDescriptorWrapper.resolve(at: descriptorOffset, in: machO.context)
            // The descriptor names the type without its arguments: the record
            // of a generic type's specialization — `Box<Int>`'s, which the
            // compiler prespecializes and emits under its full-metadata
            // symbol (`…ySiGMf`) alone, with no `…N` at the address point —
            // would read as `Box`, a real-looking, wrong type. The
            // arguments follow the record in a layout this naming does not
            // read, so a generic type is not named; the same rule the
            // single-lookup reading applies to an accessor.
            if let genericContext = try descriptor.genericContext(in: machO.context), !genericContext.parameters.isEmpty {
                return nil
            }
            return try SymbolicDemangler.demangleContext(for: descriptor, in: machO.context)
        } catch {
            return nil
        }
    }
}
