@_spi(Internals) import Demangling
import FoundationToolbox
import MachOFoundation
import MachOSwiftSection
import OrderedCollections
import SwiftDeclaration
@_spi(Support) import SwiftIndexing
@_spi(Internals) import SwiftInspection
import SwiftObjCInterop
import SwiftSymbols

/// Reading the relationships of one image out of its prepared indexer.
extension SwiftRelationshipTable.Builder {
    /// Declarations come first: every later step tells the image's own types
    /// from another image's by looking them up among these.
    mutating func recordRelationships<MachO: MachOSwiftSectionRepresentableWithCache>(of indexer: SwiftDeclarationIndexer<MachO>) throws {
        try recordDeclarations(of: indexer)
        try recordSuperclasses(of: indexer)
        try recordConformances(of: indexer)
        try recordRefinedProtocols(of: indexer)
        try recordObjCFacts(of: indexer)
        try recordExtendedTypes(of: indexer)
    }

    // MARK: - Declarations

    private mutating func recordDeclarations(of indexer: SwiftDeclarationIndexer<some MachOSwiftSectionRepresentableWithCache>) throws {
        let mangledNameTable = indexer.mangledNameTable
        for (typeName, mangledName) in mangledNameTable.mangledNamesByTypeName {
            try Task.checkCancellation()
            recordDeclaration(kind: RelatedType.Kind(typeName.kind), mangledName: mangledName, node: typeName.node)
        }
        for (protocolName, mangledName) in mangledNameTable.mangledNamesByProtocolName {
            try Task.checkCancellation()
            let type = recordDeclaration(kind: .swiftProtocol, mangledName: mangledName, node: protocolName.node)
            declaredProtocolsByQualifiedName[type.qualifiedName] = type
        }
        recordNesting(of: indexer)
    }

    /// Files each type and protocol under the type it is declared in. One
    /// declared in an extension has the extension for a parent, and belongs
    /// under the extended type when the image declares that one.
    private mutating func recordNesting(of indexer: SwiftDeclarationIndexer<some MachOSwiftSectionRepresentableWithCache>) {
        let mangledNameTable = indexer.mangledNameTable
        func enclose(types: [TypeDefinition], protocols: [ProtocolDefinition], in enclosingTypeName: TypeName, recordingInto entriesByName: inout OrderedDictionary<String, SwiftRelationshipTable.Entry>) {
            guard let enclosingMangledName = mangledNameTable.mangledNamesByTypeName[enclosingTypeName] else { return }
            let mangledNames = types.compactMap { mangledNameTable.mangledNamesByTypeName[$0.typeName] }
                + protocols.compactMap { mangledNameTable.mangledNamesByProtocolName[$0.protocolName] }
            for mangledName in mangledNames where mangledName != enclosingMangledName {
                entriesByName[mangledName]?.enclosingTypeName = enclosingMangledName
            }
        }
        for (typeName, typeDefinition) in indexer.allTypeDefinitions {
            enclose(types: typeDefinition.typeChildren, protocols: typeDefinition.protocolChildren, in: typeName, recordingInto: &declaredEntriesByName)
        }
        for (extensionName, extensionDefinitions) in indexer.typeExtensionDefinitions {
            guard let extendedTypeName = extensionName.typeName else { continue }
            for extensionDefinition in extensionDefinitions {
                enclose(types: extensionDefinition.types, protocols: extensionDefinition.protocols, in: extendedTypeName, recordingInto: &declaredEntriesByName)
            }
        }
    }

    @discardableResult
    private mutating func recordDeclaration(kind: RelatedType.Kind, mangledName: String, node: NodeReference) -> RelatedType {
        let entry = Self.entry(kind: kind, name: mangledName, qualifiedName: node.print(using: .interfaceTypeBuilderOnly), node: node, imagePath: imagePath)
        declaredEntriesByName[mangledName] = entry
        return entry.type
    }

    // MARK: - Superclasses

    private mutating func recordSuperclasses(of indexer: SwiftDeclarationIndexer<some MachOSwiftSectionRepresentableWithCache>) throws {
        let mangledNamesByTypeName = indexer.mangledNameTable.mangledNamesByTypeName
        for (className, superclass) in indexer.classInheritanceTable.superclassesByClassName {
            try Task.checkCancellation()
            guard case .inherits(let inheritedClass) = superclass,
                  let mangledClassName = mangledNamesByTypeName[className],
                  let subclass = declaredEntriesByName[mangledClassName]?.type
            else { continue }

            if let objcClassName = inheritedClass.objcClassName {
                superclassesByClassName[mangledClassName] = objcClass(named: objcClassName)
                subclassesByObjCClassName[objcClassName, default: []].append(subclass)
                continue
            }

            // The generic class itself is what the type tables list and what a
            // caller asks about; the bound name stays for a caller holding a
            // specialized class, whose name is the bound one.
            let superclassName = inheritedClass.nominalMangledName ?? inheritedClass.qualifiedName
            superclassesByClassName[mangledClassName] = relatedType(
                kind: .swiftClass,
                name: superclassName,
                qualifiedName: inheritedClass.qualifiedName,
                node: inheritedClass.typeName.node
            )
            for name in Set([superclassName, inheritedClass.mangledName ?? superclassName]) {
                subclassesBySwiftClassName[name, default: []].append(subclass)
            }
        }
    }

    // MARK: - Conformances

    private mutating func recordConformances(of indexer: SwiftDeclarationIndexer<some MachOSwiftSectionRepresentableWithCache>) throws {
        // Naming a type prints and mangles it, and one protocol has thousands
        // of conformers: each name is spelled once.
        var typesByTypeName: [TypeName: RelatedType] = [:]
        var protocolsByProtocolName: [ProtocolName: RelatedType] = [:]
        for (protocolName, typeNames) in indexer.conformingTypesByProtocolName {
            try Task.checkCancellation()
            let conformedProtocol = relatedType(kind: .swiftProtocol, node: protocolName.node)
            protocolsByProtocolName[protocolName] = conformedProtocol
            for typeName in typeNames {
                let conformer = typesByTypeName[typeName] ?? conformingType(named: typeName)
                typesByTypeName[typeName] = conformer
                conformersByProtocolName[conformedProtocol.name, default: []].append(conformer)
            }
        }
        for (typeName, protocolNames) in indexer.conformingProtocolNamesByTypeName {
            guard let conformer = typesByTypeName[typeName] else { continue }
            for protocolName in protocolNames {
                guard let conformedProtocol = protocolsByProtocolName[protocolName] else { continue }
                conformedProtocolsByTypeName[conformer.name, default: []].append(conformedProtocol)
            }
        }
    }

    // MARK: - Extended Types

    /// A type the image only extends stands in no relationship here, and is
    /// one the image refers to all the same: it can be asked about by name.
    private mutating func recordExtendedTypes(of indexer: SwiftDeclarationIndexer<some MachOSwiftSectionRepresentableWithCache>) throws {
        // Looked up by declaration, not by name: an extension's symbols spell
        // the signature of a type declared in a constrained extension
        // otherwise than its descriptor does (`namesSameDeclaration(as:)`) —
        // and the descriptor is what a declaration, a conformance, a
        // superclass and an extension declaring a type are named from.
        let superclassNames = indexer.classInheritanceTable.superclassesByClassName.values.compactMap { superclass -> TypeName? in
            guard case .inherits(let inheritedClass) = superclass else { return nil }
            return inheritedClass.typeName
        }
        var recordedTypeNodesByOwnName: [String: [NodeReference]] = [:]
        for typeName in Array(indexer.allTypeDefinitions.keys) + Array(indexer.conformingProtocolNamesByTypeName.keys) + superclassNames {
            guard let ownName = Self.ownName(ofTypeDeclaredBy: Self.declarationNode(ofTypeNamedBy: typeName.node)) else { continue }
            recordedTypeNodesByOwnName[ownName, default: []].append(typeName.node)
        }
        for extensionName in indexer.typeExtensionDefinitions.keys {
            try Task.checkCancellation()
            guard let extendedTypeName = extensionName.typeName, indexer.allTypeDefinitions[extendedTypeName] == nil else { continue }
            let typeName = TypeName(node: Self.unboundTypeNode(of: extendedTypeName.node), kind: extendedTypeName.kind)
            if let ownName = Self.ownName(ofTypeDeclaredBy: Self.declarationNode(ofTypeNamedBy: typeName.node)) {
                guard recordedTypeNodesByOwnName[ownName]?.contains(where: { $0.namesSameDeclaration(as: typeName.node) }) != true else { continue }
                recordedTypeNodesByOwnName[ownName, default: []].append(typeName.node)
            }
            _ = conformingType(named: typeName)
        }
        // A C type imported under a `typedef` of its own (`NSNotificationName`)
        // is mangled as the alias, which does not say what it is: a struct for
        // all but the Core Foundation types. One the image has a descriptor or
        // a conformance of is recorded by now, as what those say.
        for extensionName in indexer.typeAliasExtensionDefinitions.keys {
            try Task.checkCancellation()
            _ = relatedType(kind: .swiftStruct, node: extensionName.node)
        }
        for extensionName in indexer.protocolExtensionDefinitions.keys {
            try Task.checkCancellation()
            guard let protocolName = extensionName.protocolName else { continue }
            if let runtimeName = Self.objcProtocolName(of: protocolName.node) {
                referencedObjCProtocolNames.insert(runtimeName)
            } else {
                _ = relatedType(kind: .swiftProtocol, node: protocolName.node)
            }
        }
    }

    /// The generic type itself for one bound to arguments, as
    /// `extension Array where Element == Int` names it.
    private static func unboundTypeNode(of node: NodeReference) -> NodeReference {
        guard node.kind == .type, let boundNode = node.children.first else { return node }
        switch boundNode.kind {
        case .boundGenericClass, .boundGenericStructure, .boundGenericEnum, .boundGenericOtherNominalType: return boundNode.children.first ?? node
        default: return node
        }
    }

    /// The runtime name of a protocol imported from Objective-C.
    private static func objcProtocolName(of node: some DemanglingNode) -> String? {
        let declarationNode = declarationNode(ofTypeNamedBy: node)
        guard declarationNode.kind == .protocol, isImportedFromC(typeDeclaredBy: declarationNode) else { return nil }
        return ownName(ofTypeDeclaredBy: declarationNode)
    }

    // MARK: - Conforming Types

    private mutating func conformingType(named typeName: TypeName) -> RelatedType {
        if let objcClassName = NodeTypeNaming.objCClassBareName(of: typeName.node.materialize()) {
            return objcClass(named: objcClassName)
        }
        return relatedType(kind: RelatedType.Kind(typeName.kind), node: typeName.node)
    }

    // MARK: - Protocol Refinements

    private mutating func recordRefinedProtocols<MachO: MachOSwiftSectionRepresentableWithCache>(of indexer: SwiftDeclarationIndexer<MachO>) throws {
        let mangledNamesByProtocolName = indexer.mangledNameTable.mangledNamesByProtocolName
        for (protocolName, protocolDefinition) in indexer.allProtocolDefinitions {
            try Task.checkCancellation()
            guard let mangledProtocolName = mangledNamesByProtocolName[protocolName],
                  let refiningProtocol = declaredEntriesByName[mangledProtocolName]?.type
            else { continue }

            let protocolType: MachOSwiftSection.`Protocol`
            do {
                protocolType = try MachOSwiftSection.`Protocol`(descriptor: protocolDefinition.protocolDescriptor, in: indexer.machO.context)
            } catch {
                #log(.error, "the protocols \(refiningProtocol.qualifiedName, privacy: .public) refines are missing: \(String(describing: error), privacy: .public)")
                continue
            }
            for refinedProtocol in refinedProtocols(of: protocolType, in: indexer.machO) {
                refinedProtocolsByProtocolName[refiningProtocol.name, default: []].append(refinedProtocol)
                switch refinedProtocol.kind {
                case .objcProtocol:
                    refiningProtocolsByObjCProtocolName[refinedProtocol.name, default: []].append(refiningProtocol)
                default:
                    refiningProtocolsBySwiftProtocolName[refinedProtocol.name, default: []].append(refiningProtocol)
                }
            }
        }
    }

    /// The protocol entries of the requirement signature whose subject is
    /// `Self`, mangled `x`. An entry that names nothing is dropped rather than
    /// guessed at.
    private mutating func refinedProtocols(of protocolType: MachOSwiftSection.`Protocol`, in machO: some MachOSwiftSectionRepresentableWithCache) -> [RelatedType] {
        var refinedProtocols: [RelatedType] = []
        for requirement in protocolType.requirementInSignatures where requirement.paramManagledName.rawString == "x" {
            guard case .protocol(let reference) = requirement.content else { continue }
            switch reference {
            case .symbol(let symbol):
                guard let node = try? SymbolicDemangler.demangleType(for: symbol, in: machO.context) else { continue }
                refinedProtocols.append(relatedType(kind: .swiftProtocol, node: node))
            case .element(.swift(let descriptor)):
                guard let node = try? SymbolicDemangler.demangleContext(for: .protocol(descriptor), in: machO.context) else { continue }
                refinedProtocols.append(relatedType(kind: .swiftProtocol, node: node))
            case .element(.objc(let objcProtocol)):
                guard let runtimeName = try? objcProtocol.name(in: machO.context), !runtimeName.isEmpty else { continue }
                referencedObjCProtocolNames.insert(runtimeName)
                refinedProtocols.append(.objcProtocol(named: runtimeName, imagePath: nil))
            }
        }
        return refinedProtocols
    }

    // MARK: - Objective-C Facts

    /// A Swift class's class object is its Swift metadata, which points at the
    /// nominal type descriptor its definition was built from, so the two are
    /// paired by that descriptor. The runtime name could not do it: a class
    /// declared `@objc(Name)` carries neither its module nor its nesting there.
    ///
    /// A class without a class object is known by its descriptor as well. Its
    /// name and its protocols are recorded here because the image's Objective-C
    /// table may not have the class at all.
    private mutating func recordObjCFacts(of indexer: SwiftDeclarationIndexer<some MachOSwiftSectionRepresentableWithCache>) throws {
        let mangledNameTable = indexer.mangledNameTable
        let runtimeNamesByDescriptorOffset = SwiftClassObjectIndex.shared.runtimeNamesByClassDescriptorOffset(in: indexer.machO)
        let classesWithoutClassObjectByDescriptorOffset = Dictionary(
            SwiftClassWithoutClassObjectIndex.shared.classes(in: indexer.machO).map { ($0.descriptorOffset, $0) }
        ) { first, _ in first }
        let adoptedProtocolNamesByDescriptorOffset = SwiftClassWithoutClassObjectIndex.shared.adoptedProtocolRuntimeNamesByDescriptorOffset(in: indexer.machO)
        for (typeName, typeDefinition) in indexer.allTypeDefinitions {
            try Task.checkCancellation()
            guard case .class(let classDescriptor) = typeDefinition.typeContextDescriptorWrapper,
                  let mangledName = mangledNameTable.mangledNamesByTypeName[typeName]
            else { continue }
            if let runtimeName = runtimeNamesByDescriptorOffset[classDescriptor.offset] {
                objcClassNamesBySwiftClassName[mangledName] = runtimeName
            } else if let swiftClass = classesWithoutClassObjectByDescriptorOffset[classDescriptor.offset] {
                recordClassWithoutClassObject(
                    named: mangledName,
                    objcSideName: swiftClass.name,
                    adoptedProtocolNames: adoptedProtocolNamesByDescriptorOffset[classDescriptor.offset] ?? []
                )
            }
        }
        for (protocolName, protocolDefinition) in indexer.objcProtocolDefinitions {
            guard let runtimeName = protocolDefinition.objcRuntimeName,
                  let mangledName = mangledNameTable.mangledNamesByProtocolName[protocolName]
            else { continue }
            objcProtocolNamesBySwiftProtocolName[mangledName] = runtimeName
        }
    }

    private mutating func recordClassWithoutClassObject(named mangledName: String, objcSideName: String, adoptedProtocolNames: [String]) {
        guard let swiftClass = declaredEntriesByName[mangledName]?.type else { return }
        objcSideNamesByClassNameWithoutClassObject[mangledName] = objcSideName
        for protocolName in adoptedProtocolNames {
            referencedObjCProtocolNames.insert(protocolName)
            adoptedObjCProtocolsByClassName[mangledName, default: []].append(.objcProtocol(named: protocolName, imagePath: nil))
            adoptersByObjCProtocolName[protocolName, default: []].append(swiftClass)
        }
    }

    // MARK: - Naming

    private mutating func objcClass(named runtimeName: String) -> RelatedType {
        referencedObjCClassNames.insert(runtimeName)
        return .objcClass(named: runtimeName, imagePath: nil)
    }

    /// The type a relationship names by `node`: the image's own declaration,
    /// or a type of another image, which is recorded as referred to.
    private mutating func relatedType(kind: RelatedType.Kind, node: some DemanglingNode) -> RelatedType {
        guard let mangledName = try? mangleAsString(node) else {
            let qualifiedName = node.print(using: .interfaceTypeBuilderOnly)
            return relatedType(kind: kind, name: qualifiedName, qualifiedName: qualifiedName, node: node)
        }
        if let entry = declaredEntriesByName[mangledName] ?? referencedEntriesByName[mangledName] {
            return entry.type
        }
        return relatedType(kind: kind, name: mangledName, qualifiedName: node.print(using: .interfaceTypeBuilderOnly), node: node)
    }

    private mutating func relatedType(kind: RelatedType.Kind, name: String, qualifiedName: String, node: some DemanglingNode) -> RelatedType {
        if let entry = declaredEntriesByName[name] ?? referencedEntriesByName[name] {
            return entry.type
        }
        let entry = Self.entry(kind: kind, name: name, qualifiedName: qualifiedName, node: node, imagePath: nil)
        referencedEntriesByName[name] = entry
        return entry.type
    }

    private static func entry(kind: RelatedType.Kind, name: String, qualifiedName: String, node: some DemanglingNode, imagePath: String?) -> SwiftRelationshipTable.Entry {
        let declarationNode = declarationNode(ofTypeNamedBy: node)
        return SwiftRelationshipTable.Entry(
            type: RelatedType(kind: kind, name: name, qualifiedName: qualifiedName, imagePath: imagePath),
            ownName: ownName(ofTypeDeclaredBy: declarationNode) ?? qualifiedName,
            isImportedFromC: isImportedFromC(typeDeclaredBy: declarationNode)
        )
    }

    /// The node of the type itself, without its generic arguments.
    private static func declarationNode<TypeNode: DemanglingNode>(ofTypeNamedBy node: TypeNode) -> TypeNode {
        var declarationNode = node
        while declarationNode.kind == .type || declarationNode.kind == .boundGenericClass, let wrappedNode = declarationNode.children.first {
            declarationNode = wrappedNode
        }
        return declarationNode
    }

    /// By the module the type is declared in directly: one a Swift extension
    /// declares inside a C type is the extending module's.
    private static func isImportedFromC(typeDeclaredBy declarationNode: some DemanglingNode) -> Bool {
        guard let contextNode = declarationNode.children.first, contextNode.kind == .module else { return false }
        return contextNode.text == objcModule || contextNode.text == cModule
    }

    /// `nil` for a name that is no plain identifier, such as the one the
    /// importer derives for a C enum's error type.
    private static func ownName(ofTypeDeclaredBy declarationNode: some DemanglingNode) -> String? {
        guard let nameNode = declarationNode.children.at(1) else { return nil }
        switch nameNode.kind {
        case .identifier:
            return nameNode.text
        case .localDeclName,
             .privateDeclName:
            return nameNode.children.last { $0.kind == .identifier }?.text
        default:
            return nil
        }
    }
}
