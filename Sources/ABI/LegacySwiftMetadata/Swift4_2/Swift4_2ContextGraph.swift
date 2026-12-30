@_spi(Internals) import Demangling
import MachOBase
import MachOSwiftSection

/// The context descriptors a Swift 4.2 image's lists and names lead to, read
/// before anything is written: which of them can be rewritten is only known
/// when what they depend on has been read too.
///
/// Follows references with a list of what is still to be read, never by
/// calling itself: a damaged file can lead anywhere, and back.
final class Swift4_2ContextGraph {
    /// Why a context is not rewritten, and the section it was found through.
    struct Failure {
        let section: String
        let reason: String
    }

    private let image: LegacyImage
    private let names: Swift4_2MangledNames
    private let reflectionRecords: Swift4_2ReflectionRecords

    private(set) var contexts: [UInt64: Swift4_2Context] = [:]
    private(set) var failures: [UInt64: Failure] = [:]
    /// Every address asked for, in that order.
    private(set) var addresses: [UInt64] = []
    /// What is around each private type, by the address of the anonymous
    /// context it is in. That context's own parent is always the module.
    private(set) var enclosures: [UInt64: Swift4_2Enclosure] = [:]

    private var sections: [UInt64: String] = [:]
    private var pendingAddresses: [UInt64] = []
    /// Whether the name at an address can be rewritten: many records can share
    /// one that is long. Good for as long as the contexts stay as they are.
    private var nameVerdicts: [UInt64: Result<Void, any Error>] = [:]
    /// The names whose contexts have been asked for.
    private var searchedNames: Set<UInt64> = []
    /// What the name of an extended type says of its parameters, which every
    /// type in the extension asks for.
    private var parameterCountsByName: [UInt64: [Int]] = [:]

    init(image: LegacyImage, names: Swift4_2MangledNames, reflectionRecords: Swift4_2ReflectionRecords) {
        self.image = image
        self.names = names
        self.reflectionRecords = reflectionRecords
    }

    // MARK: - Collecting

    /// Asks for the context at `address`. The first caller's `section` is the
    /// one a failure is reported for.
    func add(_ address: UInt64, foundThrough section: String) {
        guard sections.updateValue(sections[address] ?? section, forKey: address) == nil else { return }
        addresses.append(address)
        pendingAddresses.append(address)
    }

    /// Asks for the contexts the mangled name at `address` refers to. One that
    /// cannot be read is for its user to report.
    func addContexts(namedAt address: UInt64?, foundThrough section: String) {
        guard let address, searchedNames.insert(address).inserted, let name = try? names.name(at: address) else { return }
        for context in name.referencedContexts {
            add(context, foundThrough: section)
        }
    }

    /// Asks for the contexts the constraints at `requirementAddresses` name.
    func addContexts(namedInRequirementsAt requirementAddresses: some Sequence<UInt64>, foundThrough section: String) {
        for nameAddress in typeNames(inRequirementsAt: requirementAddresses) {
            addContexts(namedAt: nameAddress, foundThrough: section)
        }
    }

    /// Reads everything asked for, and what that refers to in turn. Called
    /// once, when everything has been asked for. `symbolTable` still has the
    /// symbols where the file has them.
    func readReachableContexts(namedIn symbolTable: SymbolTableRewriter) {
        defer { nameVerdicts.removeAll() }
        var readCount = 0
        while readCount < pendingAddresses.count {
            let address = pendingAddresses[readCount]
            readCount += 1
            let section = sections[address] ?? ""
            do {
                let context = try Swift4_2Context(at: address, in: image)
                if case .extension(let extendedTypeName) = context.content {
                    // Without it the extension stands for nothing.
                    _ = try names.name(at: extendedTypeName)
                }
                contexts[address] = context
                addReferences(of: context, foundThrough: section)
            } catch {
                failures[address] = Failure(section: section, reason: SkippedRecordList.reason(of: error))
            }
        }
        pendingAddresses.removeAll()
        failContextsWithoutAnOrder()

        enclosures = Swift4_2EnclosureFinder(image: image, names: names, reflectionRecords: reflectionRecords, graph: self, symbolTable: symbolTable).enclosures()
        guard !enclosures.isEmpty else { return }
        // A private type now comes after the type it is in.
        failContextsWithoutAnOrder()
        if failExtensionsOfUnreadableTypes() {
            failContextsWithoutAnOrder()
        }
    }

    /// An extension stands for nothing when its type is named as one inside
    /// others, and nobody knows which. Returns whether there was one.
    private func failExtensionsOfUnreadableTypes() -> Bool {
        var hasFailures = false
        for context in contextsInOrder {
            guard case .extension(let extendedTypeName) = context.content else { continue }
            do {
                _ = try rewritableName(at: extendedTypeName)
            } catch {
                failures[context.address] = Failure(section: section(leadingTo: context), reason: SkippedRecordList.reason(of: error))
                contexts[context.address] = nil
                hasFailures = true
            }
        }
        return hasFailures
    }

    private func addReferences(of context: Swift4_2Context, foundThrough section: String) {
        if case .context(let parent) = context.parent {
            add(parent, foundThrough: section)
        }
        if let genericSignature = context.genericSignature {
            addContexts(namedInRequirementsAt: genericSignature.requirementAddresses, foundThrough: section)
        }
        switch context.content {
        case .extension(let extendedTypeName):
            addContexts(namedAt: extendedTypeName, foundThrough: section)
        case .type(let typeDescriptor):
            guard case .class(let classDescriptor) = typeDescriptor.kind else { break }
            switch classDescriptor.superclass {
            case .context(let superclass), .slot(_, let superclass): add(superclass, foundThrough: section)
            case .externalSlot, .objectiveCClass, nil: break
            }
        case .module, .anonymous:
            break
        }
    }

    /// The mangled names in a `where` clause: the right-hand sides of
    /// same-type and superclass constraints.
    private func typeNames(inRequirementsAt requirementAddresses: some Sequence<UInt64>) -> [UInt64] {
        requirementAddresses.compactMap { requirementAddress in
            let fields = RecordFields<Swift4_2Layout.GenericRequirement>(at: requirementAddress)
            guard let flags = try? image.uint32(at: fields.address(of: \.flags)) else { return nil }
            switch GenericRequirementKind(rawValue: Swift4_2GenericRequirementFlags(rawValue: flags).kind) {
            case .sameType, .baseClass: return try? image.relativeTarget(at: fields.address(of: \.content))
            default: return nil
            }
        }
    }

    // MARK: - Order

    /// The readable contexts, each after those its own name is made of.
    private(set) var contextsInOrder: [Swift4_2Context] = []

    /// The contexts the context cannot be named without. A name printed for a
    /// type runs through its parents, and for an extension through the type it
    /// extends and its `where` clause.
    private func dependencies(of context: Swift4_2Context) -> Set<UInt64> {
        var dependencies: Set<UInt64> = []
        if case .context(let parent) = self.parent(of: context) {
            dependencies.insert(parent)
        }
        if case .extension(let extendedTypeName) = context.content {
            let constrainingTypeNames = context.genericSignature.map { typeNames(inRequirementsAt: $0.requirementAddresses) } ?? []
            for nameAddress in [extendedTypeName] + constrainingTypeNames {
                dependencies.formUnion((try? names.name(at: nameAddress))?.referencedContexts ?? [])
            }
        }
        return dependencies
    }

    /// Puts the contexts in order, and fails those there is no order for: one
    /// that depends on an unreadable context, or by way of others on itself. A
    /// reader following such parents would never arrive.
    private func failContextsWithoutAnOrder() {
        contextsInOrder.removeAll()
        var dependenciesByContext: [UInt64: Set<UInt64>] = [:]
        var dependentsByContext: [UInt64: [UInt64]] = [:]
        var missingDependencyCounts: [UInt64: Int] = [:]
        var depths: [UInt64: Int] = [:]
        var readyAddresses: [UInt64] = []
        for address in addresses {
            guard let context = contexts[address] else { continue }
            let dependencies = self.dependencies(of: context)
            dependenciesByContext[address] = dependencies
            missingDependencyCounts[address] = dependencies.count
            for dependency in dependencies {
                dependentsByContext[dependency, default: []].append(address)
            }
            if dependencies.isEmpty {
                readyAddresses.append(address)
            }
        }

        var orderedCount = 0
        while orderedCount < readyAddresses.count {
            let address = readyAddresses[orderedCount]
            orderedCount += 1
            let depth = depths[address, default: 0] + 1
            // Deeper than a reader follows.
            guard depth < ContextDescriptorParentChain.maximumLength else { continue }
            if let context = contexts[address] {
                contextsInOrder.append(context)
            }
            for dependent in dependentsByContext[address] ?? [] {
                depths[dependent] = max(depths[dependent, default: 0], depth)
                missingDependencyCounts[dependent, default: 0] -= 1
                if missingDependencyCounts[dependent] == 0 {
                    readyAddresses.append(dependent)
                }
            }
        }

        let orderedAddresses = Set(contextsInOrder.map(\.address))
        let unreadableAddresses = Set(failures.keys)
        for address in addresses where contexts[address] != nil && !orderedAddresses.contains(address) {
            let unreadableDependency = dependenciesByContext[address]?.first(where: unreadableAddresses.contains)
            let reason = if let unreadableDependency {
                "the context at \(unreadableDependency.hexadecimalDescription) it depends on cannot be read"
            } else {
                "the contexts around it cannot be read, or lead back to one another"
            }
            failures[address] = Failure(section: sections[address] ?? "", reason: reason)
            contexts[address] = nil
        }
    }

    // MARK: - Asking

    /// The section whose list led to the context first.
    func section(leadingTo context: Swift4_2Context) -> String {
        sections[context.address] ?? ""
    }

    /// The name at `address`, if every context it refers to can be rewritten.
    func rewritableName(at address: UInt64) throws -> Swift4_2MangledName {
        let name = try names.name(at: address)
        let verdict = nameVerdicts[address] ?? Result {
            for context in name.referencedContexts where contexts[context] == nil {
                throw UnreadableRecordError(reason: "the mangled name at \(address.hexadecimalDescription) refers to the context at \(context.hexadecimalDescription), which cannot be read")
            }
            try checkArgumentLists(of: name)
        }
        nameVerdicts[address] = verdict
        try verdict.get()
        return name
    }

    /// Throws for a name with generic arguments of types around a private one
    /// that nothing in the file names: no reader could tell whose they are.
    private func checkArgumentLists(of name: Swift4_2MangledName) throws {
        guard !enclosures.isEmpty, name.mayHaveSeveralArgumentLists else { return }
        for address in name.referencedContexts {
            guard let context = contexts[address], let nestingDepth = self.nestingDepth(ofPrivateType: context) else { continue }
            guard let argumentListCount = name.argumentListCount(of: address), argumentListCount <= nestingDepth else {
                throw UnreadableRecordError(reason: "the mangled name at \(name.address.hexadecimalDescription) has the generic arguments of the types around the one at \(address.hexadecimalDescription), and the file does not say which these are")
            }
        }
    }

    /// How many types deep the type is declared, itself included. `nil` for one
    /// that is not private nor inside a private type, whose parents are as the
    /// compiler wrote them, and where the parents do not tell.
    private func nestingDepth(ofPrivateType context: Swift4_2Context) -> Int? {
        var nestingDepth = 0
        var isPrivate = false
        var currentContext = context
        while true {
            switch currentContext.content {
            case .module: return isPrivate ? nestingDepth : nil
            case .extension: return nil
            case .anonymous:
                isPrivate = true
                if case .extension? = enclosures[currentContext.address]?.surroundings { return nil }
            case .type: nestingDepth += 1
            }
            // Ends: the contexts here have an order.
            guard case .context(let parentAddress) = self.parent(of: currentContext), let enclosingContext = contexts[parentAddress] else { return nil }
            currentContext = enclosingContext
        }
    }

    /// What the context is declared in. The record of a private type's
    /// anonymous context does not say so, and this is the type around where
    /// that is known. An extension around it is no context of the file, and only
    /// in ``enclosures``.
    func parent(of context: Swift4_2Context) -> Swift4_2Context.Parent {
        if let enclosingType = enclosures[context.address]?.enclosingType {
            return .context(enclosingType)
        }
        return context.parent
    }

    /// The type's name as a mangled name spells it out, or `nil` for one
    /// inside anything but modules and other types.
    func nominalTypeName(of context: Swift4_2Context) -> Swift4_2NominalTypeName? {
        guard let typeDescriptor = context.typeDescriptor else { return nil }
        let category: Swift4_2NominalTypeName.Category = if typeDescriptor.flags.isCTypedef {
            .typedef
        } else if case .class = typeDescriptor.kind {
            .class
        } else {
            .valueType
        }
        var typeNames: [String] = []
        var enclosingContext = context
        // Ends: the contexts here have an order.
        while case .type(let enclosingType) = enclosingContext.content {
            typeNames.append(Swift4_2NominalTypeName.typeName(enclosingType.name, relatedEntityName: enclosingType.relatedEntityName))
            guard case .context(let parentAddress) = enclosingContext.parent, let parent = contexts[parentAddress] else { return nil }
            enclosingContext = parent
        }
        guard case .module(let moduleName) = enclosingContext.content else { return nil }
        return Swift4_2NominalTypeName(category: category, moduleName: moduleName, typeNames: typeNames.reversed())
    }

    // MARK: - Generic parameters

    /// How to name the parameters in scope in `context`.
    func parameterMangling(for context: Swift4_2Context) -> GenericParameterMangling {
        var cumulativeParameterCounts: [Int] = []
        var enclosingContext: Swift4_2Context? = context
        while let currentContext = enclosingContext {
            if let genericSignature = currentContext.genericSignature {
                let parameterCount = genericSignature.parameters.count
                cumulativeParameterCounts.append(parameterCount)
                // An extension has all parameters of the type it extends in
                // one list, whatever levels of that type declare them.
                if case .extension(let extendedTypeName) = currentContext.content, parameterCount > 1 {
                    cumulativeParameterCounts += self.cumulativeParameterCounts(inExtendedTypeNamedAt: extendedTypeName, parameterCount: parameterCount)
                }
            }
            enclosingContext = if case .context(let parentAddress) = parent(of: currentContext) { contexts[parentAddress] } else { nil }
        }
        return GenericParameterMangling(cumulativeParameterCounts: cumulativeParameterCounts)
    }

    /// How to name the parameters of another image's type, of which only its
    /// descriptor's symbol is known. That tells whether the type is declared
    /// in another type: if not, all its parameters are one level. If so,
    /// nothing says which level has how many, and only the first of all has a
    /// certain place.
    static func parameterMangling(forTypeWithDescriptorSymbol symbolName: String) -> GenericParameterMangling {
        let nominalTypeKinds: Set<Node.Kind> = [.structure, .enum, .class]
        var typeCount = 0
        if let symbolNode = try? demangleAsNodeTransient(symbolName) {
            for node in symbolNode where nominalTypeKinds.contains(node.kind) {
                typeCount += 1
            }
        }
        return GenericParameterMangling(cumulativeParameterCounts: [typeCount == 1 ? Int.max : 1])
    }

    /// The extended type is spelled in the extension's own parameters,
    /// `Outer<A>.Inner<B>`, each with its depth. Empty when that does not
    /// account for every parameter; they then count as one level.
    private func cumulativeParameterCounts(inExtendedTypeNamedAt nameAddress: UInt64, parameterCount: Int) -> [Int] {
        let cumulativeParameterCounts = parameterCountsByName[nameAddress] ?? (try? names.name(at: nameAddress)).map(Self.cumulativeParameterCounts(inExtendedTypeNamed:)) ?? []
        parameterCountsByName[nameAddress] = cumulativeParameterCounts
        return cumulativeParameterCounts.last == parameterCount ? cumulativeParameterCounts : []
    }

    /// Empty for a name that cannot be read, or leaves out a depth.
    private static func cumulativeParameterCounts(inExtendedTypeNamed name: Swift4_2MangledName) -> [Int] {
        // Which type a reference stands for makes no difference here.
        let placeholderResolver: DemangleSymbolicReferenceResolver = { _, _, referenceIndex in
            Node.createTransient(kind: .type, child: .createTransient(kind: .typeSymbolicReference, index: UInt64(referenceIndex)))
        }
        guard let typeNode = try? demangleAsNodeTransient(name.text, isType: true, symbolicReferenceResolver: placeholderResolver) else { return [] }

        var parametersByDepth: [UInt64: Set<UInt64>] = [:]
        for node in typeNode where node.kind == .dependentGenericParamType {
            guard let depth = node.children.at(0)?.index, let index = node.children.at(1)?.index else { return [] }
            parametersByDepth[depth, default: []].insert(index)
        }
        var cumulativeParameterCounts: [Int] = []
        for (expectedDepth, level) in parametersByDepth.sorted(by: { $0.key < $1.key }).enumerated() {
            guard level.key == UInt64(expectedDepth) else { return [] }
            cumulativeParameterCounts.append((cumulativeParameterCounts.last ?? 0) + level.value.count)
        }
        return cumulativeParameterCounts
    }
}
