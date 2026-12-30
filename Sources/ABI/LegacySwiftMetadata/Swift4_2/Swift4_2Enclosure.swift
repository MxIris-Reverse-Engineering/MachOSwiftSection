@_spi(Internals) import Demangling
import MachOBase
import MachOSwiftSection

/// What a private type, or one local to a function, is declared in.
///
/// The type sits in an anonymous context. Swift 5 declares that in the type
/// around, Swift 4.2 always in the module
/// (`AnonymousContextDescriptorBuilder::getParent`), so an outermost private
/// type, a nested one and a local one look the same.
struct Swift4_2Enclosure: Equatable {
    /// How a reader is to tell the type from others.
    enum Naming: Equatable {
        /// By where it is declared and its name, as in a Swift 5 file.
        case declaredName
        /// By its private discriminator too, which its whole mangled name has.
        case mangledName(String)
        /// By the address of its anonymous context, as readers do for a local
        /// type.
        case position
    }

    /// The type around, or `nil` for none that is known: the type then goes
    /// by its module.
    var enclosingType: UInt64?
    /// Whether the file tells what is around the type.
    var isRecorded: Bool
    var naming: Naming

    static let unrecorded = Self(enclosingType: nil, isRecorded: false, naming: .position)
}

/// Finds out from other records what the private types of an image are
/// declared in.
///
/// - The Objective-C runtime name of a class spells out everything around it.
/// - A bound generic type has a list of arguments for each type around it (see
///   ``Swift4_2MangledName/enclosingArgumentLists(of:)``). When a stored
///   property's type has the parameters of the property's own type in the
///   lists of the types around it, one by one and at the same depth, these are
///   the same types: inside `Seal<A>`, `Seal<A>.State` is how its own `State`
///   is written.
///
/// The first goes before the second. Whatever neither tells stays unknown,
/// and so does a type for which the second gives several answers.
struct Swift4_2EnclosureFinder {
    private struct PrivateType {
        let context: Swift4_2Context
        let name: String
        let anonymousContext: UInt64
    }

    /// The argument lists a private type has for the types around it in the
    /// type of one of `owner`'s stored properties.
    private struct Mention {
        let anonymousContext: UInt64
        let owner: Swift4_2Context
        /// Outermost first.
        let enclosingArgumentLists: [[Node]]
    }

    private let image: LegacyImage
    private let names: Swift4_2MangledNames
    private let reflectionRecords: Swift4_2ReflectionRecords
    private let graph: Swift4_2ContextGraph

    /// `graph` has its contexts in order, so that every chain of parents ends.
    init(image: LegacyImage, names: Swift4_2MangledNames, reflectionRecords: Swift4_2ReflectionRecords, graph: Swift4_2ContextGraph) {
        self.image = image
        self.names = names
        self.reflectionRecords = reflectionRecords
        self.graph = graph
    }

    /// One for every anonymous context around a private or local type, by the
    /// context's address.
    func enclosures() -> [UInt64: Swift4_2Enclosure] {
        let privateTypes = self.privateTypes()
        guard !privateTypes.isEmpty else { return [:] }
        let classNodes = self.classNodes(of: privateTypes)
        var enclosures = self.enclosures(by: classNodes)

        let mentions = self.mentions(of: privateTypes.filter { enclosures[$0.anonymousContext] == nil })
        let enclosingTypes = self.enclosingTypes(by: mentions, knowing: enclosures.compactMapValues(\.enclosingType))
        for privateType in privateTypes where enclosures[privateType.anonymousContext] == nil {
            if let enclosingType = enclosingTypes[privateType.anonymousContext] {
                enclosures[privateType.anonymousContext] = Swift4_2Enclosure(enclosingType: enclosingType, isRecorded: true, naming: .declaredName)
            } else {
                enclosures[privateType.anonymousContext] = Swift4_2Enclosure.unrecorded
            }
        }
        distinguishTypesOfOneName(privateTypes, by: classNodes, in: &enclosures)
        return enclosures
    }

    private func privateTypes() -> [PrivateType] {
        var privateTypes: [PrivateType] = []
        var typeCounts: [UInt64: Int] = [:]
        for address in graph.addresses {
            guard let context = graph.contexts[address], let typeDescriptor = context.typeDescriptor,
                  case .context(let anonymousContextAddress) = context.parent, let anonymousContext = graph.contexts[anonymousContextAddress],
                  case .anonymous = anonymousContext.content, anonymousContext.genericSignature == nil,
                  case .context(let moduleAddress) = anonymousContext.parent, case .module? = graph.contexts[moduleAddress]?.content
            else { continue }
            typeCounts[anonymousContextAddress, default: 0] += 1
            privateTypes.append(PrivateType(context: context, name: typeDescriptor.name, anonymousContext: anonymousContextAddress))
        }
        // The compiler writes one for each type. One for several stays as it
        // is: what is around one type need not be around the others.
        return privateTypes.filter { typeCounts[$0.anonymousContext] == 1 }
    }

    // MARK: - Objective-C names

    /// What the Objective-C names of the private classes stand for, by the
    /// anonymous context. A class with a name of its own choice, and a generic
    /// one, has none.
    private func classNodes(of privateTypes: [PrivateType]) -> [UInt64: Node] {
        // A damaged list fails the rewrite later, when it is written to.
        let classes = (try? image.swiftClassMetadata()) ?? []
        var classAddresses: [UInt64: UInt64] = [:]
        for fields in classes {
            guard case .address(let descriptorAddress)? = try? image.pointerSlot(at: fields.address(of: \.descriptor)) else { continue }
            classAddresses[descriptorAddress] = classAddresses[descriptorAddress] ?? fields.address
        }

        var classNodes: [UInt64: Node] = [:]
        for privateType in privateTypes {
            guard let classAddress = classAddresses[privateType.context.address],
                  let runtimeName = try? Swift4_2Context.ClassDescriptor.objectiveCClassName(at: classAddress, in: image), runtimeName.hasPrefix("_Tt"),
                  let classNode = (try? demangleAsNodeTransient(runtimeName))?.first(where: { $0.kind == .class }),
                  let nameNode = classNode.children.at(1)
            else { continue }
            let name = nameNode.kind == .identifier ? nameNode.text : nameNode.children.at(1)?.text
            guard name == privateType.name else { continue }
            classNodes[privateType.anonymousContext] = classNode
        }
        return classNodes
    }

    private func enclosures(by classNodes: [UInt64: Node]) -> [UInt64: Swift4_2Enclosure] {
        guard !classNodes.isEmpty else { return [:] }
        var typesByName: [Swift4_2NominalTypeName: UInt64] = [:]
        for address in graph.addresses {
            guard let context = graph.contexts[address], let typeName = graph.nominalTypeName(of: context) else { continue }
            typesByName[typeName] = typesByName[typeName] ?? address
        }
        return classNodes.mapValues { enclosure(ofClass: $0, typesByName: typesByName) }
    }

    private func enclosure(ofClass classNode: Node, typesByName: [Swift4_2NominalTypeName: UInt64]) -> Swift4_2Enclosure {
        let namedContextKinds: Set<Node.Kind> = [.module, .extension, .class, .structure, .enum]
        guard var contextNode = classNode.children.first else { return .unrecorded }
        var naming = Swift4_2Enclosure.Naming.declaredName
        // Out of the function, closure or accessor a local type is in. A
        // Swift 5 file has the type around these, and does not name them.
        while !namedContextKinds.contains(contextNode.kind) {
            guard let enclosingNode = contextNode.children.first else { return .unrecorded }
            contextNode = enclosingNode
            naming = .position
        }
        switch contextNode.kind {
        case .module:
            return Swift4_2Enclosure(enclosingType: nil, isRecorded: true, naming: naming)
        case .extension:
            // The type is declared in a context of the extension's own, and
            // the file may have none.
            return .unrecorded
        default:
            guard let enclosingType = Swift4_2NominalTypeName(contextNode).flatMap({ typesByName[$0] }) else { return .unrecorded }
            return Swift4_2Enclosure(enclosingType: enclosingType, isRecorded: true, naming: naming)
        }
    }

    // MARK: - Generic arguments

    private func mentions(of privateTypes: [PrivateType]) -> [Mention] {
        guard !privateTypes.isEmpty else { return [] }
        let anonymousContexts = Dictionary(privateTypes.map { ($0.context.address, $0.anonymousContext) }, uniquingKeysWith: { first, _ in first })
        var mentions: [Mention] = []
        for address in graph.addresses {
            guard let owner = graph.contexts[address], let fieldDescriptor = reflectionRecords.fieldDescriptor(of: owner, in: graph) else { continue }
            for nameAddress in reflectionRecords.typeNames(in: fieldDescriptor) {
                guard let name = try? names.name(at: nameAddress), name.mayHaveSeveralArgumentLists else { continue }
                for mentionedType in name.referencedContexts {
                    guard let anonymousContext = anonymousContexts[mentionedType] else { continue }
                    mentions += name.enclosingArgumentLists(of: mentionedType).map { enclosingArgumentLists in
                        Mention(anonymousContext: anonymousContext, owner: owner, enclosingArgumentLists: enclosingArgumentLists)
                    }
                }
            }
        }
        return mentions
    }

    /// The types the mentions tell to be around, by the anonymous context.
    /// `knownTypes` has those already known.
    private func enclosingTypes(by mentions: [Mention], knowing knownTypes: [UInt64: UInt64]) -> [UInt64: UInt64] {
        guard !mentions.isEmpty else { return [:] }
        var enclosingTypes: [UInt64: UInt64] = [:]
        // What is around one private type may only show in the properties of
        // another, once it is known what that one is in.
        for _ in 0 ..< Swift4_2MangledName.deepestNesting {
            let typesSoFar = knownTypes.merging(enclosingTypes) { known, _ in known }
            var answers: [UInt64: Set<UInt64>] = [:]
            for mention in mentions {
                guard let enclosingType = self.enclosingType(by: mention, knowing: typesSoFar) else { continue }
                answers[mention.anonymousContext, default: []].insert(enclosingType)
            }
            let nextTypes = answers.compactMapValues { $0.count == 1 ? $0.first : nil }
            guard nextTypes != enclosingTypes else { break }
            enclosingTypes = nextTypes
        }
        return enclosingTypes
    }

    /// The one of the types around the property, its own included, that is as
    /// deep as the mentioned type's lists of arguments go. `nil` when the
    /// arguments are not the parameters of these types.
    private func enclosingType(by mention: Mention, knowing knownTypes: [UInt64: UInt64]) -> UInt64? {
        let argumentLists = mention.enclosingArgumentLists
        let candidates = typesAround(mention.owner, knowing: knownTypes)
        guard !argumentLists.isEmpty, argumentLists.count <= candidates.count else { return nil }
        var parameterDepth: UInt64 = 0
        var parameterCount = 0
        for (candidate, arguments) in zip(candidates, argumentLists) {
            // A signature has the parameters of the types around as well.
            let cumulativeParameterCount = candidate.genericSignature?.parameters.count ?? parameterCount
            guard cumulativeParameterCount - parameterCount == arguments.count else { return nil }
            for (parameterIndex, argument) in arguments.enumerated() {
                guard Self.isParameter(argument, atDepth: parameterDepth, index: UInt64(parameterIndex)) else { return nil }
            }
            if !arguments.isEmpty {
                parameterDepth += 1
            }
            parameterCount = cumulativeParameterCount
        }
        return candidates[argumentLists.count - 1].address
    }

    /// The type and those around it, outermost first, without the private ones
    /// and what is inside them: nothing in there has an anonymous context of
    /// its own. Empty when they are not all known, or one is in an extension.
    private func typesAround(_ context: Swift4_2Context, knowing knownTypes: [UInt64: UInt64]) -> [Swift4_2Context] {
        var types: [Swift4_2Context] = []
        var currentContext = context
        while true {
            let parentAddress: UInt64
            switch currentContext.content {
            case .module:
                return types.reversed()
            case .extension:
                return []
            case .anonymous:
                types.removeAll()
                guard let enclosingType = knownTypes[currentContext.address] else { return [] }
                parentAddress = enclosingType
            case .type:
                types.append(currentContext)
                guard case .context(let address) = currentContext.parent else { return [] }
                parentAddress = address
            }
            guard let parent = graph.contexts[parentAddress] else { return [] }
            currentContext = parent
        }
    }

    private static func isParameter(_ argument: Node, atDepth depth: UInt64, index: UInt64) -> Bool {
        let node = argument.kind == .type ? argument.children.first ?? argument : argument
        return node.kind == .dependentGenericParamType && node.children.at(0)?.index == depth && node.children.at(1)?.index == index
    }

    // MARK: - Names

    /// Where a type is declared and its name, which is all of it a Swift 5
    /// file without symbols has.
    private struct DeclaredName: Hashable {
        enum Scope: Hashable {
            case module(String)
            case type(UInt64)
        }

        let scope: Scope
        let name: String
    }

    /// Two files of a module can each have a private type of one name. Readers
    /// keep types by name, so these need another.
    private func distinguishTypesOfOneName(_ privateTypes: [PrivateType], by classNodes: [UInt64: Node], in enclosures: inout [UInt64: Swift4_2Enclosure]) {
        var typeCounts: [DeclaredName: Int] = [:]
        for address in graph.addresses {
            guard let context = graph.contexts[address], let declaredName = self.declaredName(of: context, enclosures: enclosures) else { continue }
            typeCounts[declaredName, default: 0] += 1
        }
        for privateType in privateTypes where enclosures[privateType.anonymousContext]?.naming == .declaredName {
            guard let declaredName = self.declaredName(of: privateType.context, enclosures: enclosures), typeCounts[declaredName, default: 0] > 1 else { continue }
            let naming: Swift4_2Enclosure.Naming = if let mangledName = classNodes[privateType.anonymousContext].flatMap(Self.mangledName(ofPrivateClass:)) {
                .mangledName(mangledName)
            } else {
                .position
            }
            enclosures[privateType.anonymousContext]?.naming = naming
        }
    }

    /// `nil` for a type in an extension, and for one that goes by something
    /// else.
    private func declaredName(of context: Swift4_2Context, enclosures: [UInt64: Swift4_2Enclosure]) -> DeclaredName? {
        guard let typeDescriptor = context.typeDescriptor, case .context(var parentAddress) = context.parent, var parent = graph.contexts[parentAddress] else { return nil }
        if case .anonymous = parent.content {
            guard let enclosure = enclosures[parentAddress], enclosure.naming != .position,
                  case .context(let recordedParentAddress) = parent.parent,
                  let enclosingContext = graph.contexts[enclosure.enclosingType ?? recordedParentAddress]
            else { return nil }
            parent = enclosingContext
            parentAddress = enclosingContext.address
        }
        switch parent.content {
        case .module(let moduleName): return DeclaredName(scope: .module(moduleName), name: typeDescriptor.name)
        case .type: return DeclaredName(scope: .type(parentAddress), name: typeDescriptor.name)
        case .extension, .anonymous: return nil
        }
    }

    private static func mangledName(ofPrivateClass classNode: Node) -> String? {
        guard classNode.children.at(1)?.kind == .privateDeclName else { return nil }
        return try? mangleAsString(Node.createTransient(kind: .global, child: classNode))
    }
}

extension LegacyImage {
    /// The metadata of the image's Swift classes. The Objective-C class list
    /// has the class objects, which for a Swift class are its metadata.
    func swiftClassMetadata() throws -> [RecordFields<ClassMetadataObjCInterop.Layout>] {
        let swiftClassFlags: UInt64 = 0b11
        return try recordAddresses(inSection: "__objc_classlist", stride: MemoryLayout<UInt64>.size).compactMap { slot in
            guard case .address(let classAddress)? = try? pointerSlot(at: slot) else { return nil }
            let fields = RecordFields<ClassMetadataObjCInterop.Layout>(at: classAddress)
            guard let data = try? uint64(at: fields.address(of: \.data)), data & swiftClassFlags != 0 else { return nil }
            return fields
        }
    }
}
