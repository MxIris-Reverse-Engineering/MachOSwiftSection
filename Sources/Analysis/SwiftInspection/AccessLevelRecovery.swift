import MachOSwiftSection
@_spi(Internals) import Demangling
@_spi(Internals) import SwiftSymbols

/// Reads access levels off the symbols of one image (evolution proposal
/// `access-level-recovery`). The declaration model and the dump both ask
/// here, so the two cannot disagree.
package struct AccessLevelRecovery: Sendable {
    /// What is said of a declaration that takes an access level. One that
    /// takes none — a protocol requirement, an enum case, a deinitializer, a
    /// local type, whatever is imported from C — gets no answer at all.
    package struct Answer: Sendable, Hashable {
        package let level: RecoveredAccessLevel
        /// `nil` for the two levels that say what is not known.
        package let evidence: AccessLevelEvidence?

        package init(_ level: RecoveredAccessLevel, _ evidence: AccessLevelEvidence) {
            self.init(level: level, evidence: evidence)
        }

        private init(level: RecoveredAccessLevel, evidence: AccessLevelEvidence?) {
            self.level = level
            self.evidence = evidence
        }

        package static let undetermined = Answer(level: .undetermined, evidence: nil)
        package static let limitedByEnclosingDeclaration = Answer(level: .limitedByEnclosingDeclaration, evidence: nil)
    }

    /// What a class's members go by besides the names of their own symbols.
    private struct ClassFacts {
        /// The implementations of the slots its vtable introduces. The symbol
        /// of a method descriptor says so too, unless it was stripped.
        var vtableSlotSymbolNames: Set<String> = []

        /// Whether the class may export the body of every method, whatever
        /// the method's access.
        var mayExportEveryMethodBody = false
    }

    private var classFacts: ClassFacts?

    private let symbols: SymbolExportLookup

    package init?(in machO: some MachOSwiftSectionRepresentableWithCache) {
        guard let symbols = SwiftSymbolIndexStore.shared.exportLookup(in: machO) else { return nil }
        self.symbols = symbols
    }

    /// The same rules for the members of one class, some of which its vtable
    /// decides. `methodDescriptors` are the class's own, `memberSymbolNames`
    /// its members' as the image has them.
    ///
    /// Only a class of a module built without library evolution needs any of
    /// it: there an `open` class exports the body of every method, because a
    /// subclass in another module re-emits the whole vtable — and it does not
    /// leave out a method that has no slot, as an `@objc dynamic` one.
    package func forMembers(
        ofClassNamed nameNode: NodeReference,
        methodDescriptors: [MethodDescriptor],
        memberSymbolNames: () -> [String],
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) -> AccessLevelRecovery {
        var recovery = self
        recovery.classFacts = ClassFacts()
        guard !isBuiltWithLibraryEvolution(moduleOf: nameNode) else { return recovery }
        for methodDescriptor in methodDescriptors {
            // One name alone: identical functions may share the address.
            guard let symbols = methodDescriptor.implementationSymbols(in: machO), symbols.count == 1, let symbol = symbols.first else { continue }
            recovery.classFacts?.vtableSlotSymbolNames.insert(Self.implementationName(ofSymbolNamed: symbol.name))
        }
        let mayExportEveryMethodBody = recovery.mayExportEveryMethodBody(ofClassWithMemberSymbolNames: memberSymbolNames())
        recovery.classFacts?.mayExportEveryMethodBody = mayExportEveryMethodBody
        return recovery
    }
}

// MARK: - Types and protocols

extension AccessLevelRecovery {
    /// The level of a nominal type or a protocol. `nil` for one imported from
    /// C and for a local type, which take none.
    package func accessLevel(
        of descriptor: some ContextDescriptorProtocol,
        named nameNode: NodeReference,
        verdict: DescriptorExportVerdict,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) -> Answer? {
        if verdict == .declarationIsCImported { return nil }
        switch Self.scope(ofNominalNamed: nameNode) {
        case .ownFile: return Answer(.fileprivate, .privateDiscriminator)
        case .insidePrivateOrLocalDeclaration: return .limitedByEnclosingDeclaration
        case .functionBody: return nil
        case .undetermined: break
        }
        // Where no symbol names the anonymous context, a private type's name
        // comes out without its discriminator; the context is still there.
        if let parent = (try? descriptor.parent(in: machO.context))?.resolved, parent.isAnonymous {
            return Answer(.fileprivate, .privateDiscriminator)
        }
        if DescriptorExportVerdict.isEnclosedByAnonymousContext(descriptor, in: machO) { return .limitedByEnclosingDeclaration }
        switch verdict {
        case .exported:
            return Answer(.public, .exportedSymbol)
        case .notExported:
            return Answer(symbols.hidesVisibleDeclarations ? .nonpublic : .internal, .symbolNotExported)
        case .imageHasNoExportInformation, .symbolNameUnresolvable, .declarationIsCImported:
            return .undetermined
        }
    }

    /// The level of an `@objc` protocol declared in Swift. It has no symbol
    /// of its own, so only a private one is told.
    package func accessLevel(ofObjCProtocolNamed nameNode: NodeReference) -> Answer? {
        switch Self.scope(ofNominalNamed: nameNode) {
        case .ownFile: Answer(.fileprivate, .privateDiscriminator)
        case .insidePrivateOrLocalDeclaration: .limitedByEnclosingDeclaration
        case .functionBody: nil
        case .undetermined: .undetermined
        }
    }

    /// What the levels of a type's stored properties go by.
    package enum StoredPropertyScope {
        /// Each one's own symbols.
        case ownSymbols

        /// The type is private or local, or inside one that is, and records
        /// no level for them.
        case enclosingDeclaration

        /// The type is this image's copy of what a C header declares, and
        /// they take no level.
        case importedFromC
    }

    /// Reads the contexts as well as the name, for an image that no longer
    /// names them.
    package static func storedPropertyScope(
        of descriptor: some ContextDescriptorProtocol,
        named nameNode: NodeReference,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) -> StoredPropertyScope {
        if (try? descriptor.isCImportedContextDescriptor(in: machO.context)) == true { return .importedFromC }
        let isEnclosed = DescriptorExportVerdict.isPrivateOrLocal(nameNode) || DescriptorExportVerdict.isEnclosedByAnonymousContext(descriptor, in: machO)
        return isEnclosed ? .enclosingDeclaration : .ownSymbols
    }

    private enum NominalScope {
        case ownFile
        case insidePrivateOrLocalDeclaration
        /// Declared in a function, where a type takes no access level.
        case functionBody
        case undetermined
    }

    private static func scope(ofNominalNamed nameNode: NodeReference) -> NominalScope {
        var nominalNode = nameNode
        while !nominalNode.kind.declaresNominal, let wrappedNode = nominalNode.children.first {
            nominalNode = wrappedNode
        }
        guard nominalNode.kind.declaresNominal, nominalNode.children.count > 1 else { return .undetermined }
        let declaredName = nominalNode.children[1]
        if declaredName.kind == .localDeclName || declaredName.isPositionBasedPrivateName { return .functionBody }
        if DescriptorExportVerdict.isPrivateOrLocal(nominalNode.children[0]) { return .insidePrivateOrLocalDeclaration }
        return declaredName.kind == .privateDeclName ? .ownFile : .undetermined
    }
}

// MARK: - Members

extension AccessLevelRecovery {
    /// The level of a function, initializer, property or subscript, declared
    /// in a type, in an extension or at the top level. `node` is the tree of
    /// one of its symbols, `symbolNames` those it is reached through: a
    /// function's implementation, the accessors of a property or subscript.
    ///
    /// `isReachedThroughAnotherDeclaration` says that callers do not go
    /// through its own symbols: an `override` is reached through the
    /// overridden method's dispatch thunk, an `@objc` member through its
    /// selector. That they are not exported then says nothing.
    ///
    /// `nil` for what takes no level: a deinitializer, a local function, a
    /// member of a type imported from C.
    ///
    /// A default implementation may be known by nothing but a symbol named
    /// after its requirement: the thunk that a module built with library
    /// evolution makes of it, or a witness that a conformance takes from it
    /// and the linker folded with that thunk. It is undetermined, but for a
    /// property with a property descriptor of its own. The conforming type a
    /// witness names is not what the implementation belongs to; a
    /// conformance's own witnesses are not asked about here.
    package func accessLevel(
        ofMember node: NodeReference,
        reachedThrough symbolNames: [String],
        isReachedThroughAnotherDeclaration: Bool = false
    ) -> Answer? {
        guard let declaration = node.memberDeclaration, let contextNode = declaration.children.first,
              !Self.isTypeImportedFromC(contextNode)
        else { return nil }
        let discriminatedNameKind = declaration.children.dropFirst().first { $0.kind == .privateDeclName || $0.kind == .localDeclName }?.kind
        if discriminatedNameKind == .localDeclName { return nil }
        if DescriptorExportVerdict.isPrivateOrLocal(contextNode) { return .limitedByEnclosingDeclaration }
        if discriminatedNameKind == .privateDeclName { return Answer(.fileprivate, .privateDiscriminator) }
        if contextNode.kind == .protocol {
            return hasPropertyDescriptor(ofDefaultImplementation: declaration, reachedThrough: symbolNames) ? Answer(.public, .propertyDescriptor) : .undetermined
        }
        guard symbols.hasExportInformation else { return .undetermined }

        var symbolNames = symbolNames.map(Self.implementationName(ofSymbolNamed:))
        let isPropertyOrSubscript = declaration.kind == .variable || declaration.kind == .subscript
        if isPropertyOrSubscript, let readingAccessorName = readingAccessorName(ofPropertyReachedThrough: symbolNames), !symbolNames.contains(readingAccessorName) {
            symbolNames.append(readingAccessorName)
        }
        let isGlobal = contextNode.kind == .module
        if isPropertyOrSubscript, !isGlobal, symbolNames.contains(where: hasPropertyDescriptor(forAccessorNamed:)) {
            return Answer(.public, .propertyDescriptor)
        }
        let vtableSlotNames = mayHaveVTableSlots(membersOf: contextNode) ? symbolNames.compactMap(vtableSlotName(forSymbolNamed:)) : []
        if vtableSlotNames.contains(where: isMethodDescriptorVisible(ofMemberNamed:)) {
            return Answer(.public, .methodDescriptor)
        }
        // A class member with a slot is judged by its descriptors alone: the
        // class may export the bodies of its internal and private methods.
        if vtableSlotNames.isEmpty,
           !(isReachedThroughAnotherDeclaration && classFacts?.mayExportEveryMethodBody == true),
           !mayBelongToAnUnknownClassBody(contextNode),
           symbolNames.contains(where: isExported) {
            return Answer(.public, .exportedSymbol)
        }
        guard !isReachedThroughAnotherDeclaration,
              !isCopiedFromAnotherModule(declaredIn: contextNode),
              symbolNames.contains(where: isInImage)
        else { return .undetermined }

        guard symbols.hidesVisibleDeclarations else { return Answer(.internal, .symbolNotExported) }
        // The linker keeps visible declarations out of the trie. What the
        // compiler emits for those alone still tells: in a module built with
        // library evolution, a member in the vtable would have its dispatch
        // thunk. That a property has no property descriptor does not settle
        // it, as a public one may have none: for a `mutating get`, for a type
        // that is `~Copyable` or `~Escapable`, its own or the property's.
        let wouldLeaveATrace = !vtableSlotNames.isEmpty && isBuiltWithLibraryEvolution(moduleOf: contextNode)
        return Answer(wouldLeaveATrace ? .internal : .nonpublic, .symbolNotExported)
    }

    /// Whether the context is a C type itself, not an extension of one.
    private static func isTypeImportedFromC(_ contextNode: NodeReference) -> Bool {
        guard contextNode.kind.declaresNominal, let moduleName = contextNode.outermostModuleName else { return false }
        return moduleName == CImportedModuleNames.objectiveC || moduleName == CImportedModuleNames.cSynthesized
    }

    /// Whether the property that a requirement's default implementation is
    /// has a property descriptor. It is named after the property, a member of
    /// the protocol's extension; `requirementNode` is the requirement's tree,
    /// after which its accessors' thunks are named. Finds none of a
    /// constrained extension, whose constraints the thunk does not name.
    private func hasPropertyDescriptor(ofDefaultImplementation requirementNode: NodeReference, reachedThrough symbolNames: [String]) -> Bool {
        guard requirementNode.kind == .variable || requirementNode.kind == .subscript,
              let moduleName = requirementNode.outermostModuleName
        else { return false }
        var children = Array(requirementNode.materialize().children)
        children[0] = Node.createTransient(kind: .extension, children: [Node.createTransient(kind: .module, contents: .text(moduleName)), children[0]])
        var propertyNode = Node.createTransient(kind: requirementNode.kind, children: children)
        if symbolNames.contains(where: { Self.accessor(named: Self.implementationName(ofSymbolNamed: $0))?.staticSuffix == "Z" }) {
            propertyNode = Node.createTransient(kind: .static, children: [propertyNode])
        }
        let descriptorNode = Node.createTransient(kind: .propertyDescriptor, children: [propertyNode])
        guard let descriptorName = try? mangleAsString(Node.createTransient(kind: .global, children: [descriptorNode])) else { return false }
        return isPresent(descriptorName)
    }

    /// Whether every symbol of a class member has a vtable entry its class
    /// added. An override may have one where its ABI or its access differs
    /// from the overridden method's, and its method descriptor then tells the
    /// level that a plain override hides.
    ///
    /// One symbol is not enough: `public internal(set) override` of a property
    /// that could only be read adds an entry for the setter, and the getter is
    /// still reached through the superclass. An `init` accessor, which no
    /// vtable holds, does not count.
    package func haveVTableEntriesOfTheirOwn(_ symbolNames: [String]) -> Bool {
        let dispatchedNames = Self.dispatchedImplementationNames(of: symbolNames)
        return !dispatchedNames.isEmpty && dispatchedNames.allSatisfy(hasVTableSlot)
    }

    /// The implementation symbol names that correspond to vtable-dispatched
    /// entries: strips trailing merged-function (`Tm`) and async-function-pointer
    /// (`Tu`) wrappers, and drops `init` accessors (`i`), which never occupy a
    /// vtable slot.
    package static func dispatchedImplementationNames(of symbolNames: [String]) -> [String] {
        symbolNames.map(implementationName(ofSymbolNamed:)).filter { accessor(named: $0)?.letter != "i" }
    }

    /// Whether the members of this context may be in a vtable: a class's own.
    private func mayHaveVTableSlots(membersOf contextNode: NodeReference) -> Bool {
        contextNode.typeDeclaringMember?.kind == .class
    }

    /// Whether the member may be of a class's own body, and which class's is
    /// not known here: the members of one whose parameter may be `~Copyable`
    /// are mangled, and so indexed, as an extension's. Without its vtable an
    /// exported body is no evidence, see
    /// ``forMembers(ofClassNamed:methodDescriptors:memberSymbolNames:in:)``.
    private func mayBelongToAnUnknownClassBody(_ contextNode: NodeReference) -> Bool {
        classFacts == nil && contextNode.kind == .extension && mayHaveVTableSlots(membersOf: contextNode)
            && !isBuiltWithLibraryEvolution(moduleOf: contextNode)
    }

    /// Whether the declaration belongs to a module this image does not
    /// declare: the compiler copies an `@_alwaysEmitIntoClient` function into
    /// every image that calls it and exports none of the copies, however
    /// public the function is.
    private func isCopiedFromAnotherModule(declaredIn contextNode: NodeReference) -> Bool {
        contextNode.outermostModuleName.map(symbols.isForeign(moduleNamed:)) ?? false
    }

    private func isBuiltWithLibraryEvolution(moduleOf node: NodeReference) -> Bool {
        node.outermostModuleName.map(symbols.hasDispatchThunks(ofModuleNamed:)) ?? false
    }

    /// The level of a stored property the image has no symbol of: a public
    /// one has an exported accessor it is read through.
    var answerForAStoredPropertyWithoutSymbols: Answer {
        symbols.hasExportInformation ? Answer(.nonpublic, .noAccessorSymbol) : .undetermined
    }

    /// The level of the one symbol: its member's, but not for an accessor
    /// that writes a public property and is not public itself.
    package func accessLevel(ofMemberSymbol node: NodeReference, named symbolName: String, isReachedThroughAnotherDeclaration: Bool = false) -> Answer? {
        let answer = accessLevel(ofMember: node, reachedThrough: [symbolName], isReachedThroughAnotherDeclaration: isReachedThroughAnotherDeclaration)
        let symbolName = Self.implementationName(ofSymbolNamed: symbolName)
        guard answer?.level == .public, let accessor = Self.accessor(named: symbolName), Self.writingAccessorLetters.contains(accessor.letter),
              let isVisible = visibilityOfAccessors(ofProperty: node, reachedThrough: [symbolName])
        else { return answer }
        return isVisible(symbolName) ? answer : Answer(.nonpublic, .symbolNotExported)
    }

    /// Whether the setter of a property that reads as `public` is not public
    /// itself: `public private(set)` or `public internal(set)`.
    ///
    /// `node` is the tree of one of its symbols. `isStoredVariable` says the
    /// property is a stored `var`, which always has a setter: one without a
    /// setter symbol has a setter nothing outside can call.
    package func hasNarrowerSetter(ofProperty node: NodeReference, reachedThrough symbolNames: [String], isStoredVariable: Bool) -> Bool {
        guard symbols.hasExportInformation,
              let accessor = symbolNames.lazy.compactMap({ Self.accessor(named: Self.implementationName(ofSymbolNamed: $0)) }).first,
              let isVisible = visibilityOfAccessors(ofProperty: node, reachedThrough: symbolNames)
        else { return false }
        let writingAccessorNames = Self.writingAccessorLetters.map(accessor.replacingLetter(with:))
        guard !writingAccessorNames.contains(where: isVisible) else { return false }
        return isStoredVariable || writingAccessorNames.contains(where: isInImage)
    }

    /// How the accessors of the property are told visible from outside: the
    /// way the one it is read through is. `nil` where that one is not, so
    /// that a linker hiding both is not read as a narrower setter.
    private func visibilityOfAccessors(ofProperty node: NodeReference, reachedThrough symbolNames: [String]) -> ((String) -> Bool)? {
        guard let readingAccessorName = readingAccessorName(ofPropertyReachedThrough: symbolNames.map(Self.implementationName(ofSymbolNamed:))) else { return nil }
        if let contextNode = node.memberDeclaration?.children.first, mayHaveVTableSlots(membersOf: contextNode),
           let slotName = vtableSlotName(forSymbolNamed: readingAccessorName) {
            guard isMethodDescriptorVisible(ofMemberNamed: slotName) else { return nil }
            return isMethodDescriptorVisible(ofMemberNamed:)
        }
        guard isExported(readingAccessorName) else { return nil }
        return isExported
    }

    /// A method whose method descriptor is not exported settles it: its body
    /// is exported only in a class that exports them all. Where the class has
    /// none, it may.
    private func mayExportEveryMethodBody(ofClassWithMemberSymbolNames symbolNames: [String]) -> Bool {
        var keepsABodyHidden = false
        for symbolName in symbolNames {
            let symbolName = Self.implementationName(ofSymbolNamed: symbolName)
            guard let slotName = vtableSlotName(forSymbolNamed: symbolName), !isMethodDescriptorVisible(ofMemberNamed: slotName) else { continue }
            if isExported(symbolName) { return true }
            keepsABodyHidden = keepsABodyHidden || isPresent(symbolName)
        }
        return !keepsABodyHidden
    }
}

// MARK: - Symbol names

extension AccessLevelRecovery {
    private func isExported(_ name: String) -> Bool {
        symbols.presence(ofSymbolNamed: name) == .exported || symbols.presence(ofSymbolNamed: name + "Tu") == .exported
    }

    private func isPresent(_ name: String) -> Bool {
        symbols.presence(ofSymbolNamed: name) != .absent
    }

    /// Whether the image declares the member: a stand-in for a member it only
    /// refers to has none of these.
    private func isInImage(_ name: String) -> Bool {
        isPresent(name) || isPresent(name + "Tq") || isPresent(name + "Tj")
    }

    private func hasVTableSlot(_ name: String) -> Bool {
        isPresent(name + "Tq") || classFacts?.vtableSlotSymbolNames.contains(name) == true
    }

    /// The name whose method descriptor the symbol is judged by, `nil` for a
    /// member outside the vtable. An accessor without a slot of its own — an
    /// `init` accessor, the getter written for a `~Copyable` value — goes by
    /// the one its property is read through.
    private func vtableSlotName(forSymbolNamed name: String) -> String? {
        if hasVTableSlot(name) { return name }
        guard let accessor = Self.accessor(named: name) else { return nil }
        return Self.readingAccessorLetters.map(accessor.replacingLetter(with:)).first(where: hasVTableSlot)
    }

    /// The accessor the property is read through. The member lookup leaves
    /// out the `read` accessor, the only one the compiler emits to read a
    /// value that cannot be copied.
    private func readingAccessorName(ofPropertyReachedThrough symbolNames: [String]) -> String? {
        guard let accessor = symbolNames.lazy.compactMap(Self.accessor(named:)).first else { return nil }
        return Self.readingAccessorLetters.map(accessor.replacingLetter(with:)).first(where: isInImage)
    }

    /// The compiler emits a dispatch thunk only for a method that is visible
    /// outside, so its presence is enough.
    private func isMethodDescriptorVisible(ofMemberNamed name: String) -> Bool {
        symbols.presence(ofSymbolNamed: name + "Tq") == .exported || isPresent(name + "Tj")
    }

    /// Exported or not: the compiler emits a property descriptor only for a
    /// property visible outside its module, and the linker that hides it
    /// leaves the symbol.
    private func hasPropertyDescriptor(forAccessorNamed name: String) -> Bool {
        guard let propertyName = Self.propertyName(ofAccessorOrStorageNamed: name) else { return false }
        return isPresent(propertyName + "MV")
    }

    /// The mangled name of the property or subscript whose accessor, storage,
    /// field offset or property descriptor `name` is.
    private static func propertyName(ofAccessorOrStorageNamed name: String) -> String? {
        if let accessor = accessor(named: name) { return accessor.replacingLetter(with: "p") }
        if name.hasSuffix("vp") || name.hasSuffix("vpZ") { return name }
        if name.hasSuffix("vpMV") { return String(name.dropLast(2)) }
        if name.hasSuffix("vpWvd") || name.hasSuffix("vpWvi") { return String(name.dropLast(3)) }
        return nil
    }

    /// The function a symbol stands for: one merged with an identical one is
    /// named after it, and the vtable slot of an `async` one holds its async
    /// function pointer. Both wrappers may be stacked (`…TmTu`).
    private static func implementationName(ofSymbolNamed name: String) -> String {
        var trimmed = name
        while trimmed.hasSuffix("Tm") || trimmed.hasSuffix("Tu") {
            trimmed = String(trimmed.dropLast(2))
        }
        return trimmed
    }

    /// Getter, `read`, yielding `borrow` and `borrow`.
    private static let readingAccessorLetters: [Character] = ["g", "r", "y", "b"]
    /// Setter, `modify`, `mutate`, yielding `mutate`, and the
    /// `materializeForSet` that Swift 4.2 and earlier have for `modify`.
    private static let writingAccessorLetters: [Character] = ["s", "M", "z", "x", "m"]

    private struct AccessorName {
        /// Up to and including the letter that says property (`v`) or
        /// subscript (`i`).
        let stem: Substring
        let letter: Character
        /// `Z` for a type-level one.
        let staticSuffix: String

        func replacingLetter(with letter: Character) -> String {
            "\(stem)\(letter)\(staticSuffix)"
        }
    }

    private static func accessor(named name: String) -> AccessorName? {
        var stem = Substring(name)
        let staticSuffix = stem.hasSuffix("Z") ? "Z" : ""
        stem = stem.dropLast(staticSuffix.count)
        guard let letter = stem.popLast(), "gsMrxyzbim".contains(letter), let entity = stem.last, entity == "v" || entity == "i" else { return nil }
        return AccessorName(stem: stem, letter: letter, staticSuffix: staticSuffix)
    }
}

extension Node.Kind {
    fileprivate var declaresNominal: Bool {
        switch self {
        case .structure, .class, .enum, .protocol, .typeAlias, .otherNominalType: true
        default: false
        }
    }
}

extension NodeReference {
    /// The declaration the symbol's tree is of. Looked for outside of any
    /// context, which holds other declarations: a local type's, the function
    /// around it. `nil` for a deinitializer, which has a context alone.
    fileprivate var memberDeclaration: NodeReference? {
        switch kind {
        case .function, .allocator, .constructor, .variable, .subscript:
            return self
        case .extension, .module, .type:
            return nil
        case _ where kind.declaresNominal:
            return nil
        default:
            for child in children {
                if let declaration = child.memberDeclaration { return declaration }
            }
            return nil
        }
    }
}
