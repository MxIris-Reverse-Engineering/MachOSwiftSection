import MachOSwiftSection
@_spi(Internals) import Demangling
@_spi(Internals) import SwiftSymbols

/// Reads access levels off the symbols of one image (evolution proposal
/// `access-level-recovery`). The declaration model and the dump both ask
/// here, so the two cannot disagree.
package struct AccessLevelRecovery: Sendable {
    package struct Answer: Sendable, Hashable {
        package let level: RecoveredAccessLevel
        package let evidence: AccessLevelEvidence

        package init(_ level: RecoveredAccessLevel, _ evidence: AccessLevelEvidence) {
            self.level = level
            self.evidence = evidence
        }
    }

    /// One symbol a member is reached through: a function's implementation, or
    /// an accessor of a property or subscript.
    package struct EntryPoint: Sendable {
        package let symbolName: String

        /// Whether the class's vtable has a slot introduced for it. The
        /// method descriptor's own symbol says so too, unless it was stripped.
        package let introducesVTableSlot: Bool

        package init(symbolName: String, introducesVTableSlot: Bool = false) {
            // A function merged with an identical one is named after it.
            self.symbolName = symbolName.hasSuffix("Tm") ? String(symbolName.dropLast(2)) : symbolName
            self.introducesVTableSlot = introducesVTableSlot
        }
    }

    /// What a member's symbols can be held to.
    package struct MemberTraits: OptionSet, Sendable {
        package let rawValue: Int

        package init(rawValue: Int) {
            self.rawValue = rawValue
        }

        /// The member is reached through a declaration that is not its own: an
        /// `override` through the overridden method's dispatch thunk, an
        /// `@objc` member through its selector. That its own symbols are not
        /// exported then says nothing.
        package static let isReachedThroughAnotherDeclaration = MemberTraits(rawValue: 1 << 0)

        /// The member is of a class that may export every method body,
        /// whatever the method's access, and has no method descriptor of its
        /// own to be judged by instead: see
        /// ``AccessLevelRecovery/mayExportEveryMethodBody(ofClassWithEntryPoints:)``.
        package static let bodyIsExportedRegardless = MemberTraits(rawValue: 1 << 1)
    }

    private let symbols: SymbolExportLookup

    package init?(in machO: some MachOSwiftSectionRepresentableWithCache) {
        guard let symbols = SwiftSymbolIndexStore.shared.exportLookup(in: machO) else { return nil }
        self.symbols = symbols
    }
}

// MARK: - Types and protocols

extension AccessLevelRecovery {
    /// The level of a nominal type or a protocol. `nil` for a declaration
    /// whose level the binary does not tell, for one imported from C, for a
    /// local type, which takes no access level, and for one nested in a
    /// private or local type, whose own level is recorded nowhere.
    package func accessLevel(
        of descriptor: some ContextDescriptorProtocol,
        named nameNode: NodeReference,
        verdict: DescriptorExportVerdict,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) -> Answer? {
        if verdict == .declarationIsCImported { return nil }
        switch Self.scope(ofNominalNamed: nameNode) {
        case .ownFile: return Answer(.fileprivate, .privateDiscriminator)
        case .insidePrivateOrLocalDeclaration: return nil
        case .undetermined: break
        }
        // Where no symbol names the anonymous context, a private type's name
        // comes out without its discriminator; the context is still there.
        if let parent = (try? descriptor.parent(in: machO.context))?.resolved, parent.isAnonymous {
            return Answer(.fileprivate, .privateDiscriminator)
        }
        if DescriptorExportVerdict.isEnclosedByAnonymousContext(descriptor, in: machO) { return nil }
        switch verdict {
        case .exported:
            return Answer(.public, .exportedSymbol)
        case .notExported:
            return Answer(symbols.hidesVisibleDeclarations ? .nonpublic : .internal, .symbolNotExported)
        case .imageHasNoExportInformation, .symbolNameUnresolvable, .declarationIsCImported:
            return nil
        }
    }

    /// The level of an `@objc` protocol declared in Swift. It has no symbol
    /// of its own, so only a private one is told.
    package func accessLevel(ofObjCProtocolNamed nameNode: NodeReference) -> Answer? {
        Self.scope(ofNominalNamed: nameNode) == .ownFile ? Answer(.fileprivate, .privateDiscriminator) : nil
    }

    /// Whether the type is private or local, or inside one that is: its
    /// members then have no level recorded anywhere. Read from the contexts
    /// too, for an image that no longer names them.
    package static func hidesMemberAccessLevels(
        _ descriptor: some ContextDescriptorProtocol,
        named nameNode: NodeReference,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) -> Bool {
        DescriptorExportVerdict.isPrivateOrLocal(nameNode) || DescriptorExportVerdict.isEnclosedByAnonymousContext(descriptor, in: machO)
    }

    private enum NominalScope {
        case ownFile
        case insidePrivateOrLocalDeclaration
        case undetermined
    }

    private static func scope(ofNominalNamed nameNode: NodeReference) -> NominalScope {
        var nominalNode = nameNode
        while !nominalNode.kind.declaresNominal, let wrappedNode = nominalNode.children.first {
            nominalNode = wrappedNode
        }
        guard nominalNode.kind.declaresNominal, nominalNode.children.count > 1 else { return .undetermined }
        if DescriptorExportVerdict.isPrivateOrLocal(nominalNode.children[0]) { return .insidePrivateOrLocalDeclaration }
        let declaredName = nominalNode.children[1]
        switch declaredName.kind {
        case .localDeclName: return .insidePrivateOrLocalDeclaration
        case .privateDeclName: return declaredName.isPositionBasedPrivateName ? .insidePrivateOrLocalDeclaration : .ownFile
        default: return .undetermined
        }
    }
}

// MARK: - Members

extension AccessLevelRecovery {
    /// The level of a function, initializer, property or subscript, declared
    /// in a type, in an extension or at the top level. `node` is the tree of
    /// one of its symbols.
    ///
    /// `nil` when the image holds no evidence: a protocol witness, whose
    /// symbol names the requirement and not the implementation, and a member
    /// of a private or local type.
    package func accessLevel(
        ofMember node: NodeReference,
        reachedThrough entryPoints: [EntryPoint],
        traits: MemberTraits = []
    ) -> Answer? {
        guard node.children.first?.kind != .protocolWitness,
              let declaration = node.first(of: .function, .allocator, .constructor, .variable, .subscript),
              let contextNode = declaration.children.first,
              !DescriptorExportVerdict.isPrivateOrLocal(contextNode)
        else { return nil }
        switch declaration.children.dropFirst().first(where: { $0.kind == .privateDeclName || $0.kind == .localDeclName })?.kind {
        case .privateDeclName?: return Answer(.fileprivate, .privateDiscriminator)
        case .localDeclName?: return nil
        default: break
        }
        guard symbols.hasExportInformation else { return nil }

        let isPropertyOrSubscript = declaration.kind == .variable || declaration.kind == .subscript
        let isGlobal = contextNode.kind == .module
        if isPropertyOrSubscript, !isGlobal,
           entryPoints.contains(where: { hasPropertyDescriptor(forAccessorNamed: $0.symbolName) }) {
            return Answer(.public, .propertyDescriptor)
        }
        let vtableEntryNames = entryPoints.compactMap(vtableEntryName(of:))
        if vtableEntryNames.contains(where: isMethodDescriptorVisible(ofMemberNamed:)) {
            return Answer(.public, .methodDescriptor)
        }
        // A class member with a slot is judged by its descriptors alone: the
        // class may export the bodies of its internal and private methods.
        if vtableEntryNames.isEmpty, !traits.contains(.bodyIsExportedRegardless),
           entryPoints.contains(where: { isExported($0.symbolName) }) {
            return Answer(.public, .exportedSymbol)
        }
        guard !traits.contains(.isReachedThroughAnotherDeclaration),
              !isCopiedFromAnotherModule(declaredIn: contextNode),
              entryPoints.contains(where: { isInImage($0.symbolName) })
        else { return nil }

        guard symbols.hidesVisibleDeclarations else { return Answer(.internal, .symbolNotExported) }
        // The linker keeps visible declarations out of the trie. What the
        // compiler emits for those alone still tells: a class's instance
        // property would have its property descriptor, a class's method in a
        // resilient module its dispatch thunk. A value type's property may
        // have none for its `mutating get` or for being `~Copyable`, and one
        // of a `~Copyable` type, which has no getter, never has.
        let wouldLeaveATrace = if isPropertyOrSubscript {
            declaration.kind == .variable && contextNode.isClassOrExtensionOfOne
                && node.first(of: .static, .variable)?.kind != .static
                && entryPoints.contains(where: { Self.accessor(named: $0.symbolName)?.letter == "g" })
        } else {
            symbols.hasDispatchThunks && !vtableEntryNames.isEmpty
        }
        return Answer(wouldLeaveATrace ? .internal : .nonpublic, .symbolNotExported)
    }

    /// Whether the declaration belongs to a module this image does not
    /// declare: the compiler copies an `@_alwaysEmitIntoClient` function into
    /// every image that calls it and exports none of the copies, however
    /// public the function is.
    private func isCopiedFromAnotherModule(declaredIn contextNode: NodeReference) -> Bool {
        // An extension's first child is the module that declares it.
        var node = contextNode
        while node.kind != .module, let firstChild = node.children.first {
            node = firstChild
        }
        guard node.kind == .module, let moduleName = node.text else { return false }
        return symbols.isForeign(moduleNamed: moduleName)
    }

    /// The level of a stored property none of whose accessors the member
    /// lookup found. `symbol` is what the image kept of it instead, if
    /// anything: its field offset or its `read` accessor
    /// (`SwiftSymbolIndexStore.storedPropertySymbols(for:node:in:)`).
    package func accessLevel(ofStoredPropertyWithoutAccessors symbol: DemangledSymbol?) -> Answer? {
        guard let symbol else {
            return symbols.hasExportInformation ? Answer(.nonpublic, .noAccessorSymbol) : nil
        }
        return accessLevel(ofMember: symbol.demangledNode, reachedThrough: [EntryPoint(symbolName: symbol.name)])
    }

    /// The level of the one entry point a symbol is: its member's, but not
    /// for an accessor that writes a public property and is not public itself.
    package func accessLevel(ofMemberSymbol node: NodeReference, entryPoint: EntryPoint, traits: MemberTraits = []) -> Answer? {
        let answer = accessLevel(ofMember: node, reachedThrough: [entryPoint], traits: traits)
        guard answer?.level == .public, let accessor = Self.accessor(named: entryPoint.symbolName), "sMzx".contains(accessor.letter) else { return answer }
        let getter = EntryPoint(symbolName: accessor.replacingLetter(with: "g"), introducesVTableSlot: entryPoint.introducesVTableSlot)
        let isVisible = entersThroughVTable(getter) ? isMethodDescriptorVisible : isExported
        return isVisible(getter.symbolName) && !isVisible(entryPoint.symbolName) ? Answer(.nonpublic, .symbolNotExported) : answer
    }

    /// Whether the setter of a property that reads as `public` is not public
    /// itself: `public private(set)` or `public internal(set)`.
    ///
    /// Judged only against a getter that is exported, so that a linker hiding
    /// both is not read as a narrower setter. `isStoredVariable` says the
    /// property is a stored `var`, which always has a setter: one without a
    /// setter symbol has a setter nothing outside can call.
    package func hasNarrowerSetter(
        propertyReachedThrough entryPoints: [EntryPoint],
        isStoredVariable: Bool
    ) -> Bool {
        guard symbols.hasExportInformation,
              let getter = entryPoints.first(where: { Self.accessor(named: $0.symbolName)?.letter == "g" }),
              let getterName = Self.accessor(named: getter.symbolName)
        else { return false }
        let entersThroughVTable = entersThroughVTable(getter)
        func isVisible(_ name: String) -> Bool {
            entersThroughVTable ? isMethodDescriptorVisible(ofMemberNamed: name) : isExported(name)
        }
        guard isVisible(getter.symbolName) else { return false }
        let mutatingAccessorNames = ["s", "M", "z", "x"].map(getterName.replacingLetter(with:))
        guard !mutatingAccessorNames.contains(where: isVisible) else { return false }
        return isStoredVariable || mutatingAccessorNames.contains(where: isInImage)
    }

    /// Whether the class may export the body of every method, whatever the
    /// method's access. The compiler does this for an `open` class of a
    /// module without library evolution, because a subclass in another module
    /// re-emits the whole vtable — and it does not leave out a method that
    /// has no slot, as an `@objc dynamic` one.
    ///
    /// A method whose method descriptor is not exported settles it: its body
    /// is exported only in such a class. Where the class has none, it may.
    package func mayExportEveryMethodBody(ofClassWithEntryPoints entryPoints: some Sequence<EntryPoint>) -> Bool {
        guard !symbols.hasDispatchThunks else { return false }
        var keepsABodyHidden = false
        for entryPoint in entryPoints {
            guard let name = vtableEntryName(of: entryPoint), !isMethodDescriptorVisible(ofMemberNamed: name) else { continue }
            if isExported(entryPoint.symbolName) { return true }
            keepsABodyHidden = keepsABodyHidden || isPresent(entryPoint.symbolName)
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

    private func entersThroughVTable(_ entryPoint: EntryPoint) -> Bool {
        entryPoint.introducesVTableSlot || isPresent(entryPoint.symbolName + "Tq")
    }

    /// The name whose method descriptor the entry point is judged by, `nil`
    /// for a member outside the vtable. An accessor without a slot of its own
    /// (an `init` accessor) goes by its property's getter.
    private func vtableEntryName(of entryPoint: EntryPoint) -> String? {
        if entersThroughVTable(entryPoint) { return entryPoint.symbolName }
        guard let getterName = Self.accessor(named: entryPoint.symbolName)?.replacingLetter(with: "g"), isPresent(getterName + "Tq") else { return nil }
        return getterName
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

    /// The mangled name of the property or subscript whose accessor, storage
    /// or field offset `name` is.
    private static func propertyName(ofAccessorOrStorageNamed name: String) -> String? {
        if let accessor = accessor(named: name) { return accessor.replacingLetter(with: "p") }
        if name.hasSuffix("vp") || name.hasSuffix("vpZ") { return name }
        if name.hasSuffix("vpWvd") || name.hasSuffix("vpWvi") { return String(name.dropLast(3)) }
        return nil
    }

    private struct AccessorName {
        /// Up to and including the letter that says property (`v`) or
        /// subscript (`i`).
        let stem: Substring
        let letter: Character
        /// `Z` for a type-level one.
        let staticSuffix: String

        func replacingLetter(with letter: String) -> String {
            stem + letter + staticSuffix
        }
    }

    private static func accessor(named name: String) -> AccessorName? {
        var stem = Substring(name)
        let staticSuffix = stem.hasSuffix("Z") ? "Z" : ""
        stem = stem.dropLast(staticSuffix.count)
        guard let letter = stem.popLast(), "gsMrxyzbi".contains(letter), let entity = stem.last, entity == "v" || entity == "i" else { return nil }
        return AccessorName(stem: stem, letter: letter, staticSuffix: staticSuffix)
    }
}

extension NodeReference {
    /// For the context of a member.
    fileprivate var isClassOrExtensionOfOne: Bool {
        guard kind == .extension else { return kind == .class }
        var extendedNode = children.dropFirst().first
        while let node = extendedNode, node.kind == .type { extendedNode = node.children.first }
        return extendedNode?.kind == .class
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
