import SwiftDeclaration
import SwiftDeclarationRendering
import SwiftInspection
import Demangling
import Semantic
import SwiftStdlibToolbox

/// The slice of printer state the type layer reads.
protocol TypeNodePrintableContext: NodePrintableContext {
    /// The declaration whose opaque return types `printOpaqueReturnType`
    /// asks the delegate to resolve; nil while a bare type is being printed.
    var targetNode: Node? { get }
}

protocol TypeNodePrintable: NodePrintable where Context: TypeNodePrintableContext {
    mutating func printNameInType(_ name: Node) async -> Bool
    mutating func printType(_ name: Node) async
}

extension TypeNodePrintable {
    mutating func printNameInType(_ name: Node) async -> Bool {
        switch name.kind {
        case .type,
             .weak,
             .unowned,
             .unmanaged:
            await printFirstChild(name)
        case .builtinTypeName:
            target.write(builtinTypeNameSpelling(name.text ?? ""), context: .context(for: name, state: .printType))
        case .builtinTupleType:
            target.write(builtinTypeNameSpelling("Builtin.TheTupleType"), context: .context(for: name, state: .printType))
        case .builtinFixedArray:
            // `Builtin.FixedArray<count, Element>`, what `InlineArray` stores.
            target.write(builtinTypeNameSpelling("Builtin.FixedArray"), context: .context(for: name, state: .printType))
            target.write("<")
            await printChildren(name, separator: ", ")
            target.write(">")
        case .builtinBorrow:
            target.write(builtinTypeNameSpelling("Builtin.Borrow"), context: .context(for: name, state: .printType))
            target.write("<")
            await printFirstChild(name)
            target.write(">")
        case .enum,
             .structure,
             .class,
             .protocol,
             .typeAlias:
            // The full qualified-name print (module, dots, identifier) for
            // this nominal reference runs inside one scope so the target can
            // group the writes into a single span keyed by `name`.
            target.pushTypeReferenceScope(name)
            await printType(name)
            target.popTypeReferenceScope()
        case .extension:
            // The context of a type declared in another module's extension:
            // `extension(<extending module>, <extended type>, <signature>?)`.
            // Source names such a type through the type it extends
            // (`NSView.Invalidations.Tuple`), which is what the Demangling
            // printer prints too, behind an `(extension in <module>):` prefix a
            // textual interface cannot spell. Unhandled, the whole context
            // printed as nothing and every reference lost the extended type.
            await printOptional(name.children.at(1))
        case .tuple:
            await printTuple(name)
        case .protocolList:
            await printProtocolList(name)
        case .protocolListWithClass:
            await printProtocolListWithClass(name)
        case .protocolListWithAnyObject:
            await printProtocolListWithAnyObject(name)
        case .typeList:
            await printTypeList(name)
        case .pack:
            await printPack(name)
        case .constrainedExistential:
            await printConstrainedExistential(name)
        case .constrainedExistentialRequirementList:
            await printChildren(name, separator: ", ")
        case .constrainedExistentialSelf:
            target.write("Self", context: .context(for: name, state: .printKeyword))
        case .metatype:
            await printMetatype(name)
        case .existentialMetatype:
            await printExistentialMetatype(name)
        case .opaqueReturnType:
            await printOpaqueReturnType(name)
        case .opaqueReturnTypeOf:
            // The by-name spelling of an unexpanded opaque reference (the
            // standalone-file case). Its child is the declaring entity, which
            // a type printer does not handle — so delegate whole, exactly as
            // `printOpaqueType` does, instead of printing children into an
            // empty `<<opaque return type of >>`.
            target.write(await name.print(using: delegatedPrintOptions), context: .context(for: name, state: .printType))
        case .opaqueType:
            await printOpaqueType(name)
        case .symbolicExtendedExistentialType:
            await printSymbolicExtendedExistentialType(name)
        default:
            return false
        }
        return true
    }

    mutating func printOpaqueReturnType(_ node: Node) async {
        target.write("some", context: .context(for: node, state: .printKeyword))
        if let targetNode = context.targetNode, let opaqueType = await delegate?.opaqueType(forNode: targetNode, index: node.first(of: .opaqueReturnTypeIndex)?.index?.int, spellingOptions: spellingOptions) {
            let constraintStart = target.writtenUnitCount
            target.writeSpace()
            target.write(opaqueType)
            // What the resolver supplied, marked when marking optional content
            // (evolution proposal `visibility-regions`): a projection with
            // opaque type resolution off reads `some` alone, as printing
            // without the resolver does. Only a `SemanticString` target
            // carries marks; `writtenUnitCount` is its atom count.
            if delegate?.marksOptionalContent == true, var semanticTarget = target as? SemanticString {
                // Drop the target's reference first, so the mark mutates the
                // atoms in place instead of copying the whole print so far.
                target = Target()
                semanticTarget.markAtoms(from: constraintStart, visibleUnder: .enabled(SwiftVisibilityOption.opaqueTypeResolution.rawValue))
                // `Target` is `SemanticString` here — the cast above said so.
                target = semanticTarget as! Target
            }
        }
    }

    /// An opaque type reference `OpaqueTypeRewriter` could NOT expand.
    ///
    /// Reaching this printer at all means expansion already failed — an
    /// expanded reference is replaced in the tree and never arrives here — so
    /// the honest rendering is the reference itself, spelled exactly as the
    /// dump path spells it.
    ///
    /// Delegated to the upstream `NodePrinter` rather than reimplemented,
    /// because child 0 is an entity node (`.function` / `.variable` /
    /// `.extension` / `.static` / `.getter` …) and this is a TYPE printer that
    /// handles none of those. Open-coding it would print
    /// `<<opaque return type of >>` — an empty middle, worse than the status
    /// quo. Delegation also makes the two paths byte-identical by
    /// construction, which is the same contract `accessor function at N`
    /// carries.
    ///
    /// It previously printed child 2 — the node's generic ARGUMENT LIST —
    /// which rendered a single-argument reference as the conforming type
    /// itself (`typealias B = ProbeClient.Outer`): a real, fully-qualified,
    /// wrong type. That came from commit `798bca8c` "Fix Interface missing
    /// type list of opaque type", whose observation was right (the arguments
    /// were being dropped) and whose fix was not. Since proposal 0033 every
    /// locatable reference is expanded by the rewriter and carries its
    /// arguments along, so child 2 has no reason to be printed here.
    mutating func printOpaqueType(_ name: Node) async {
        // A signature's reference is by name — a symbol carries no symbolic
        // references — so it can be spelled the way a textual interface
        // names an opaque archetype without an image in hand (evolution
        // proposal `opaque-reference-spelling-and-member-projection`).
        // A reference whose owner cannot be named keeps the upstream text.
        let spelled = name.spellingUnexpandedOpaqueReferences(as: .textualInterface)
        if spelled !== name, let text = spelled.text {
            target.write(text, context: .context(for: name, state: .printType))
            return
        }
        target.write(await name.print(using: delegatedPrintOptions), context: .context(for: name, state: .printType))
    }

    /// The options a node handed whole to the upstream `NodePrinter` prints
    /// with — `.default`, plus the spelling options this printer uses (module
    /// selectors, the `any` keyword).
    var delegatedPrintOptions: DemangleOptions {
        DemangleOptions.default.union(spellingOptions)
    }

    /// A builtin type's name, which the demangler builds whole
    /// (`Builtin.RawPointer`), with its qualifier spelled as a module selector
    /// (`Builtin::RawPointer`) when this printer uses them — the compiler's
    /// own spelling in a `.swiftinterface`.
    func builtinTypeNameSpelling(_ text: String) -> String {
        let dottedQualifier = "Builtin."
        guard context.usesModuleSelectors, text.hasPrefix(dottedQualifier) else { return text }
        return "Builtin::" + text.dropFirst(dottedQualifier.count)
    }

    mutating func printType(_ name: Node) async {
        if name.kind == .type, let firstChild = name.children.first {
            await printType(firstChild)
            return
        }
        guard let contextNode = name.children.first else { return }

        // A type declared in a function or closure body: nothing outside the
        // body can spell it, so a reference prints its declared name alone —
        // the name its declaration prints under, a comment above which names
        // the function (evolution proposal `local-type-context-names`). This
        // printer spells no function, closure or local name, and printed
        // such a reference as nothing at all (`__derived_struct_equals(_: , _: )`).
        let isLocalType = name.localTypeNaming != nil

        var resolvedCImportedModule = false
        var resolvedCImportedModuleName: String?
        // The Swift name the image's own descriptor gives a C-imported type
        // (`AnyWeakAttribute` for `__C.AGWeakAttribute`, `AGDescriptionOption`
        // for `__C.AGDescriptionOption`; evolution proposals
        // `c-imported-type-name-spelling`, `consistent-c-imported-type-spelling`):
        // what the identifier prints when no resolver spells it, with no
        // module at all when none finds the module either — the name the
        // type's declaration prints.
        let descriptorSwiftName = swiftNameFromDescriptor(ofCImportedType: name)
        if shouldPrintContext(), !isLocalType {
            let writtenUnitCountBeforeContext = target.writtenUnitCount
            if contextNode.kind == .module {
                let siblingIdentifier = name.children.at(1)?.text
                let moduleName = await resolvedModuleName(of: contextNode, siblingIdentifier: siblingIdentifier)
                resolvedCImportedModule = moduleName.isResolvedCImportedModule
                if resolvedCImportedModule {
                    resolvedCImportedModuleName = moduleName.text
                }
                if resolvedCImportedModule || descriptorSwiftName == nil {
                    target.write(moduleName.text, context: .context(for: contextNode, state: .printModule))
                }
                // The module→type separator stays inside this leaf's scope so
                // a fully-qualified top-level name (`AppKit.MenuItem`)
                // selects as one span.
                if target.writtenUnitCount != writtenUnitCountBeforeContext {
                    target.write(context.usesModuleSelectors ? "::" : ".")
                }
            } else {
                await printName(contextNode, options: NodePrintOptions(asPrefixContext: true))
                // A nested type's separator dot joins two independently
                // navigable spans (the parent type vs this leaf), so it
                // belongs to neither — emit it under a barrier, otherwise it
                // fuses onto this leaf's span (`.Locator`) and gets selected
                // with it.
                if target.writtenUnitCount != writtenUnitCountBeforeContext {
                    target.pushTypeReferenceScope(nil)
                    target.write(".")
                    target.popTypeReferenceScope()
                    await printModuleSelector(ofNestedType: name)
                }
            }
        }

        if let declarationName = name.children.at(1) {
            if declarationName.kind == .localDeclName {
                // `Visitor #1`'s identifier: the ordinal tells same-named
                // types of one body apart, which the comment above each
                // declaration does here.
                if let identifier = declarationName.children.at(1) {
                    await printIdentifier(identifier, parentKind: name.kind)
                }
            } else if declarationName.kind != .privateDeclName {
                if declarationName.kind == .identifier {
                    // A resolved C-imported module may pair with an identifier
                    // whose C spelling differs from its Swift one — `__C`'s
                    // `CFStringRef` imports as `CFString` (ClangImporter strips
                    // the CF `Ref` suffix). Rewrite only when the module itself
                    // resolved, so an unresolved `__C.CFStringRef` never
                    // renders as the half-translated `__C.CFString` — and pass
                    // the reference's declaration category, because a C name
                    // can denote a class and a protocol at once (`NSObject`).
                    if resolvedCImportedModule,
                       let identifierText = declarationName.text,
                       let delegate,
                       let swiftSpelling = await delegate.swiftName(forCName: identifierText, category: CImportedTypeNameCategory(nodeKind: name.kind)) {
                        if context.usesModuleSelectors, let resolvedCImportedModuleName, swiftSpelling.contains(".") {
                            // Imported as a member (`NSAttributedString.Key`):
                            // every level carries the module, as the compiler
                            // writes it (`Foundation::NSAttributedString.Foundation::Key`).
                            let components = swiftSpelling.split(separator: ".", omittingEmptySubsequences: false)
                            for (componentIndex, component) in components.enumerated() {
                                if componentIndex > 0 {
                                    target.write(".")
                                    target.write(resolvedCImportedModuleName, context: .context(for: contextNode, state: .printModule))
                                    target.write("::")
                                }
                                target.write(String(component), context: .context(for: declarationName, parentKind: name.kind, state: .printIdentifier))
                            }
                        } else {
                            target.write(swiftSpelling, context: .context(for: declarationName, parentKind: name.kind, state: .printIdentifier))
                        }
                    } else if let descriptorSwiftName {
                        target.write(descriptorSwiftName, context: .context(for: declarationName, parentKind: name.kind, state: .printIdentifier))
                    } else {
                        await printIdentifier(declarationName, parentKind: name.kind)
                    }
                } else if declarationName.kind == .relatedEntityDeclName {
                    // The error struct the importer synthesizes for an
                    // `NS_ERROR_ENUM`, which the mangling names through the
                    // enum: the name its descriptor gives it, as its
                    // declaration prints, else the mangling's spelling. This
                    // printer once wrote nothing for it at all
                    // (`extension __C_Synthesized.: …`).
                    if let descriptorSwiftName {
                        target.write(descriptorSwiftName, context: .context(for: declarationName, parentKind: name.kind, state: .printIdentifier))
                    } else {
                        await printRelatedEntityDeclName(declarationName, parentKind: name.kind)
                    }
                } else {
                    await printName(declarationName)
                }
            }
            if let privateDeclName = name.children.first(where: { $0.kind == .privateDeclName }) {
                await printPrivateDeclName(privateDeclName, parentKind: name.kind)
            }
        }
    }

    /// The Swift name the image's own descriptor gives the C-imported type
    /// `name` refers to, when this printer spells Swift names and the type
    /// sits directly in `__C` / `__C_Synthesized`; nil otherwise. A type
    /// nested in a C type keeps its own name, and its parent prints through
    /// this same rule when its reference is printed.
    func swiftNameFromDescriptor(ofCImportedType name: Node) -> String? {
        guard context.cImportedTypeNameSpelling == .swiftName,
              let delegate,
              let contextNode = name.children.first,
              contextNode.kind == .module,
              contextNode.text == objcModule || contextNode.text == cModule
        else { return nil }
        return delegate.cImportedTypeSwiftName(forIdentity: name)
    }

    /// Writes the module selector a nested type's own name carries — the
    /// `Foundation::` of `Swift::Duration.Foundation::TimeFormatStyle` — when
    /// this printer uses module selectors. The compiler writes one on every
    /// type it qualifies, parent printed or not
    /// (`TypePrinter::printQualifiedType`), since an extension in another
    /// module can declare a nested type its parent's module knows nothing
    /// about.
    ///
    /// Written inside the nested type's own reference scope, after the
    /// separator dot, the way a top-level type's module is. Nothing is written
    /// for a type inside a function or closure (a module selector skips local
    /// scopes, so the compiler writes none either), nor for a C-imported
    /// module spelling that does not resolve to a real module.
    mutating func printModuleSelector(ofNestedType name: Node) async {
        guard context.usesModuleSelectors, let (module, outermostTypeName) = name.declaringModuleForModuleSelector else { return }
        // A C-imported module resolves by the nested type's own name; a Swift
        // module by the outermost type's, the only name a move
        // (`@_originallyDefinedIn`) is recorded under — a nested type moves
        // with it (evolution proposal `moved-swift-type-modules`). An
        // extension's module has no such name and is not asked about.
        let moduleText = module.text ?? ""
        let isCImportedModule = moduleText == objcModule || moduleText == cModule
        let siblingIdentifier = isCImportedModule ? name.children.at(1)?.text : outermostTypeName
        let moduleName = await resolvedModuleName(of: module, siblingIdentifier: siblingIdentifier)
        guard !moduleName.text.isEmpty, moduleName.text != objcModule, moduleName.text != cModule else { return }
        target.write(moduleName.text, context: .context(for: module, state: .printModule))
        target.write("::")
    }

    mutating func printTypeList(_ name: Node) async {
        await printChildren(name)
    }

    /// A variadic-generic parameter pack's arguments, as they appear in a bound
    /// generic type (`Predicate<each Input>` instantiated as
    /// `Predicate<Foundation.URL>`).
    ///
    /// Rendered as the bare comma-separated elements — deliberately NOT the
    /// upstream `Pack{…}` spelling. Upstream's `NodePrinter` serves debug
    /// demangling, where naming the pack is the point; this printer's product
    /// is a `.swiftinterface`, where `Predicate<Pack{URL}>` does not compile
    /// and `Predicate<URL>` is what the source said. Printing the elements
    /// bare also lets them fold straight into the enclosing argument list,
    /// which is exactly the ABI meaning of a pack expansion in that position.
    ///
    /// Previously unhandled, so every pack argument printed as the empty
    /// string: 718 occurrences in SwiftUI, surfacing as `Predicate<>` and
    /// `ConformingTuple<>`.
    mutating func printPack(_ name: Node) async {
        await printChildren(name, separator: ", ")
    }

    /// A parameterized existential — `any P<Element>` (SE-0353 / SE-0346).
    ///
    /// The mangling carries the desugared form: the protocol, plus same-type
    /// requirements pinning its associated types. Upstream prints that shape
    /// literally (`any P<Self.Element == Int>`), which is right for debug
    /// demangling and is not compilable Swift.
    ///
    /// The sugar is recoverable for the same reason it is on an opaque type
    /// (see `Documentations/Internal/OpaqueReturnTypeResolution.md` §2.4): a
    /// parameterized existential CANNOT be written with a `where` clause in
    /// source, so a same-type requirement sitting here can only have come from
    /// primary-associated-type sugar. Reading the requirement's right-hand
    /// side back as the argument therefore needs no protocol facts.
    ///
    /// What DOES need them is ORDER: with several primaries, the requirement
    /// list is canonically sorted, not declaration-ordered, so `P<A, B>` and
    /// `P<B, A>` are indistinguishable from here. That case degrades to a bare
    /// `any P` rather than guessing — an argument list in the wrong order is a
    /// real, wrong, compiling type. No sample in the surveyed binaries has
    /// more than one requirement; wiring the multi-primary order through
    /// `ProtocolFactsResolver` is left to the follow-up noted in the proposal.
    mutating func printConstrainedExistential(_ name: Node) async {
        await printConstrainedExistential(name, spellsAnyKeyword: true)
    }

    /// `spellsAnyKeyword` is false only where the keyword is written already
    /// (`any P<Int>.Type`).
    mutating func printConstrainedExistential(_ name: Node, spellsAnyKeyword: Bool) async {
        if let constraint = name.children.first {
            if spellsAnyKeyword {
                target.write("any ", context: .context(for: name, state: .printKeyword))
            }
            // The keyword is this node's own, so the protocol list under it
            // must not write a second one.
            await printExistentialConstraint(constraint, parenthesizesComposition: false)
        }
        guard let requirementList = name.children.at(1),
              requirementList.children.count == 1,
              let argument = primaryAssociatedTypeArgument(ofRequirement: requirementList.children[0])
        else { return }
        await printOptional(argument, prefix: "<", suffix: ">")
    }

    /// The right-hand side of a `Self.Associated == Argument` requirement, or
    /// nil when the requirement is not that shape (a conformance or layout
    /// constraint, or a same-type whose subject is not rooted at `Self`).
    private func primaryAssociatedTypeArgument(ofRequirement requirement: Node) -> Node? {
        guard requirement.kind == .dependentGenericSameTypeRequirement,
              let subject = requirement.children.at(0),
              let argument = requirement.children.at(1)
        else { return nil }
        guard subject.contains(Node.Kind.constrainedExistentialSelf) else { return nil }
        return argument
    }

    mutating func printProtocolList(_ name: Node) async {
        await printProtocolList(name, spellsAnyKeyword: context.usesExistentialAny)
    }

    /// `spellsAnyKeyword` is false where the keyword is written already — see
    /// ``printExistentialConstraint(_:parenthesizesComposition:)`` — and
    /// whenever this printer does not use it.
    mutating func printProtocolList(_ name: Node, spellsAnyKeyword: Bool) async {
        guard let typeList = name.children.first else { return }
        if typeList.children.isEmpty {
            target.write("Any", context: .context(for: name, state: .printKeyword))
        } else {
            if spellsAnyKeyword {
                target.write("any ", context: .context(for: name, state: .printKeyword))
            }
            await printChildren(typeList, separator: " & ")
        }
    }

    mutating func printProtocolListWithClass(_ name: Node) async {
        await printProtocolListWithClass(name, spellsAnyKeyword: context.usesExistentialAny)
    }

    mutating func printProtocolListWithClass(_ name: Node, spellsAnyKeyword: Bool) async {
        guard name.children.count >= 2 else { return }
        if spellsAnyKeyword {
            target.write("any ", context: .context(for: name, state: .printKeyword))
        }
        await printOptional(name.children.at(1), suffix: " & ")
        if let protocolsTypeList = name.children.first?.children.first {
            await printChildren(protocolsTypeList, separator: " & ")
        }
    }

    mutating func printProtocolListWithAnyObject(_ name: Node) async {
        await printProtocolListWithAnyObject(name, spellsAnyKeyword: context.usesExistentialAny)
    }

    mutating func printProtocolListWithAnyObject(_ name: Node, spellsAnyKeyword: Bool) async {
        guard let protocolListNode = name.children.first, let protocolsTypeList = protocolListNode.children.first else { return }
        if protocolsTypeList.children.count > 0 {
            // A lone `AnyObject` stays bare, as the compiler leaves it.
            if spellsAnyKeyword {
                target.write("any ", context: .context(for: name, state: .printKeyword))
            }
            await printChildren(protocolsTypeList, suffix: " & ", separator: " & ")
        }
        target.write("Swift", context: .context(for: name, state: .printModule))
        target.write(context.usesModuleSelectors ? "::" : ".")
        target.write("AnyObject", context: .context(for: name, parentKind: .protocol, state: .printIdentifier))
    }

    mutating func printTuple(_ name: Node) async {
        await printChildren(name, prefix: "(", suffix: ")", separator: ", ")
    }

    mutating func printMetatype(_ name: Node) async {
        if name.children.count == 2 {
            await printFirstChild(name, suffix: " ")
        }
        guard let type = name.children.at(name.children.count == 2 ? 1 : 0)?.children.first else { return }
        if context.usesExistentialAny, type.kind.isExistentialType {
            // The metatype of an existential itself, `(any P).Type`: the
            // keyword is what tells it from the existential metatype
            // `any P.Type`, so the compiler writes it even for `Any` and
            // `AnyObject`, which it otherwise leaves bare.
            target.write("(")
            if !type.takesAnyKeyword {
                target.write("any ", context: .context(for: name, state: .printKeyword))
            }
            await printName(type)
            target.write(").")
            target.write("Type", context: .context(for: name, state: .printKeyword))
            return
        }
        let needParens = !type.isSimpleType
        target.write(needParens ? "(" : "")
        await printName(type)
        target.write(needParens ? ")" : "")
        target.write(".")
        target.write(type.kind.isExistentialType ? "Protocol" : "Type", context: .context(for: name, state: .printKeyword))
    }

    mutating func printExistentialMetatype(_ name: Node) async {
        await printExistentialMetatype(name, spellsAnyKeyword: true)
    }

    /// `spellsAnyKeyword` is false only for an existential metatype nested in
    /// another one's keyword (`any P.Type.Type`).
    mutating func printExistentialMetatype(_ name: Node, spellsAnyKeyword: Bool) async {
        if name.children.count == 2 {
            await printFirstChild(name, suffix: " ")
        }
        let instanceType = name.children.at(name.children.count == 2 ? 1 : 0)
        guard context.usesExistentialAny, let instanceType else {
            await printOptional(instanceType, suffix: ".Type")
            return
        }
        // The compiler writes the keyword for every existential metatype —
        // `any Any.Type` included — and the instance under it bare, in
        // parentheses when it is a composition (`any (P & Q).Type`).
        if spellsAnyKeyword {
            target.write("any ", context: .context(for: name, state: .printKeyword))
        }
        await printExistentialConstraint(instanceType, parenthesizesComposition: true)
        target.write(".Type")
    }

    /// Prints the constraint under an `any` keyword written already — the
    /// instance of an existential metatype (`any P.Type`), the protocol list of
    /// a parameterized existential (`any P<Int>`) — without a keyword of its
    /// own.
    ///
    /// The existential is printed here rather than through `printName`: the
    /// fragment cache is keyed by node identity, and the same node prints with
    /// the keyword in every other position. Its protocols still go through
    /// `printName`, each in its own type-reference scope.
    ///
    /// `parenthesizesComposition` parenthesizes a constraint of more than one
    /// term, as the compiler does under an existential metatype's keyword
    /// (`any (P & Q).Type`) — where the bare spelling `P & Q.Type` would bind
    /// `.Type` to `Q` alone.
    mutating func printExistentialConstraint(_ typeNode: Node, parenthesizesComposition: Bool) async {
        var constraint = typeNode
        while constraint.kind == .type, let wrappedType = constraint.children.first {
            constraint = wrappedType
        }
        let needsParentheses = parenthesizesComposition && constraint.existentialCompositionTermCount > 1
        target.write(needsParentheses ? "(" : "")
        switch constraint.kind {
        case .protocolList:
            await printProtocolList(constraint, spellsAnyKeyword: false)
        case .protocolListWithClass:
            await printProtocolListWithClass(constraint, spellsAnyKeyword: false)
        case .protocolListWithAnyObject:
            await printProtocolListWithAnyObject(constraint, spellsAnyKeyword: false)
        case .constrainedExistential:
            await printConstrainedExistential(constraint, spellsAnyKeyword: false)
        case .existentialMetatype:
            await printExistentialMetatype(constraint, spellsAnyKeyword: false)
        default:
            await printName(typeNode)
        }
        target.write(needsParentheses ? ")" : "")
    }

    /// A constrained existential still in its symbolic form: a shape reference
    /// plus the arguments that instantiate it. `SymbolicDemangler` hands a
    /// field's over as the `constrainedExistential` it stands for; a tree that
    /// did not come through it prints the same way here. This used to print the
    /// arguments alone, so `any Boxed<Int>` read as `Swift.Int` — a real,
    /// wrong type (evolution proposal `existential-any`). A shape never
    /// resolved to a type is handed to the upstream printer, which names it for
    /// what it is.
    mutating func printSymbolicExtendedExistentialType(_ name: Node) async {
        if let existentialType = ExtendedExistentialTypeResolution.existentialType(of: name) {
            await printName(existentialType)
        } else {
            target.write(await name.print(using: delegatedPrintOptions), context: .context(for: name, state: .printType))
        }
    }
}

extension Node {
    /// Whether this type, printed with existentials spelled with `any`, starts
    /// with the keyword: every existential but a lone `Any` or `AnyObject`,
    /// which the compiler leaves bare. Looks through `.type` wrappers.
    ///
    /// Such a type needs parentheses wherever a suffix would otherwise bind to
    /// its last protocol — `(any P)?`, `(any P.Type)?` — as the compiler's
    /// `isSimpleUnderPrintOptions` treats an existential printed with `any`.
    var takesAnyKeyword: Bool {
        var existential = self
        while existential.kind == .type, let wrappedType = existential.children.first {
            existential = wrappedType
        }
        switch existential.kind {
        case .protocolList:
            return !(existential.children.first?.children.isEmpty ?? true)
        case .protocolListWithAnyObject:
            return !(existential.children.first?.children.first?.children.isEmpty ?? true)
        case .protocolListWithClass,
             .existentialMetatype,
             .constrainedExistential:
            return true
        default:
            return false
        }
    }

    /// Whether this type prints starting with the `any` keyword, so a suffix
    /// such as `?` needs parentheses around it. With existentials spelled
    /// with `any` that is ``takesAnyKeyword``; without, only a constrained
    /// existential still carries the keyword — it always does — and so does
    /// an existential metatype of one (`any P<Int>.Type`, whose optional is
    /// `(any P<Int>.Type)?`).
    func printsLeadingAnyKeyword(usesExistentialAny: Bool) -> Bool {
        if usesExistentialAny {
            return takesAnyKeyword
        }
        var existential = self
        while existential.kind == .type, let wrappedType = existential.children.first {
            existential = wrappedType
        }
        switch existential.kind {
        case .constrainedExistential:
            return true
        case .existentialMetatype:
            // The instance follows an optional metatype representation.
            return existential.children.last?.printsLeadingAnyKeyword(usesExistentialAny: false) ?? false
        default:
            return false
        }
    }

    /// The number of `&`-separated terms this existential's constraint spells
    /// — protocols, a superclass, `AnyObject` — which decides, as in the
    /// compiler's `TypeBase::hasSimpleTypeRepr`, whether it needs parentheses
    /// under a metatype's keyword. Any other kind counts as one term.
    var existentialCompositionTermCount: Int {
        switch kind {
        case .protocolList:
            return children.first?.children.count ?? 0
        case .protocolListWithClass,
             .protocolListWithAnyObject:
            return 1 + (children.first?.children.first?.children.count ?? 0)
        default:
            return 1
        }
    }

    /// The `module` node naming the module that declared this nested type
    /// declaration: the module of the nearest enclosing extension, else the
    /// module at the root of its context chain — `nil` once the chain leaves
    /// types and extensions (a function, closure or anonymous context), and
    /// for anything but a type declaration, which carries no module selector
    /// of its own. The same rule as the `useModuleSelectors` option of
    /// swift-demangling's `NodePrinter`.
    ///
    /// With the module at the root comes the name of the outermost type, the
    /// one the module node is the context of; with an extension's module,
    /// `nil`.
    ///
    /// Iterative: the chain is as long as the nesting, and this walk sits
    /// outside the depth-checked `printName` recursion.
    fileprivate var declaringModuleForModuleSelector: (module: Node, outermostTypeName: String?)? {
        switch kind {
        case .class, .structure, .enum, .protocol, .otherNominalType, .typeAlias:
            break
        default:
            return nil
        }
        var context = children.first
        var contextOwner: Node = self
        while let current = context {
            switch current.kind {
            case .module:
                return (current, contextOwner.children.at(1)?.text)
            case .extension:
                guard let extensionModule = current.children.first, extensionModule.kind == .module else { return nil }
                return (extensionModule, nil)
            case .type,
                 .class, .structure, .enum, .protocol, .otherNominalType, .typeAlias,
                 .boundGenericClass, .boundGenericStructure, .boundGenericEnum, .boundGenericProtocol, .boundGenericOtherNominalType, .boundGenericTypeAlias:
                // A type's first child is the type it wraps; a nominal's is its
                // own context; a bound generic's is its unbound type.
                contextOwner = current
                context = current.children.first
            default:
                return nil
            }
        }
        return nil
    }
}
