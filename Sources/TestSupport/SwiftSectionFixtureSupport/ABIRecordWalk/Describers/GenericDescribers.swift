import Foundation
import MachOFoundation
import BinaryParseSupport
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// A generic context — a type's (`TypeGenericContext`) or another
    /// context's (`GenericContext`) — with its parameters and requirements.
    ///
    /// The descriptors it declares itself are described in full; those it
    /// takes from its parents, and the views over both (`current…`,
    /// `all…`), are spelled as the positions of the descriptors they hold.
    func describe<Header>(_ genericContext: TargetGenericContext<Header>) -> ABIRecord {
        makeRecord("TargetGenericContext", at: genericContext.offset) { record in
            record.value("size") { genericContext.size }
            record.value("depth") { genericContext.depth }
            record.value("header") {
                if let header = genericContext.header as? GenericContextDescriptorHeader {
                    return describe(header)
                }
                return describeGenericContextDescriptorHeader(genericContext.header)
            }
            record.value("parameters") { genericContext.parameters.map { describe($0) } }
            record.value("requirements") { genericContext.requirements.map { describe($0) } }
            record.value("typePackHeader") { genericContext.typePackHeader.map { describe($0) } }
            record.value("typePacks") { genericContext.typePacks.map { describe($0) } }
            record.value("valueHeader") { genericContext.valueHeader.map { describe($0) } }
            record.value("values") { genericContext.values.map { describe($0) } }
            record.field("conditionalInvertibleProtocolSet") {
                genericContext.conditionalInvertibleProtocolSet.map { .bits(UInt64($0.rawValue)) } ?? .absent
            }
            record.value("conditionalInvertibleProtocolsRequirementsCount") {
                genericContext.conditionalInvertibleProtocolsRequirementsCount.map { describe($0) }
            }
            record.value("conditionalInvertibleProtocolsRequirements") {
                genericContext.conditionalInvertibleProtocolsRequirements.map { describe($0) }
            }
            record.field("parentParameters") { Self.positionLists(genericContext.parentParameters) { $0.offset } }
            record.field("parentRequirements") { Self.positionLists(genericContext.parentRequirements) { $0.offset } }
            record.field("parentTypePacks") { Self.positionLists(genericContext.parentTypePacks) { $0.offset } }
            record.field("parentValues") { Self.positionLists(genericContext.parentValues) { $0.offset } }
            record.field("currentParameters") { Self.positionList(genericContext.currentParameters) { $0.offset } }
            record.field("currentRequirements") { Self.positionList(genericContext.currentRequirements) { $0.offset } }
            record.field("currentTypePacks") { Self.positionList(genericContext.currentTypePacks) { $0.offset } }
            record.field("currentValues") { Self.positionList(genericContext.currentValues) { $0.offset } }
            record.field("allParameters") { Self.positionLists(genericContext.allParameters) { $0.offset } }
            record.field("allRequirements") { Self.positionLists(genericContext.allRequirements) { $0.offset } }
            record.field("allTypePacks") { Self.positionLists(genericContext.allTypePacks) { $0.offset } }
            record.field("allValues") { Self.positionLists(genericContext.allValues) { $0.offset } }
            record.field("uniqueCurrentRequirements") {
                Self.positionList(genericContext.uniqueCurrentRequirements(in: context)) { $0.offset }
            }
            record.value("asGenericContextKeepsItsContents") {
                let plainGenericContext = genericContext.asGenericContext()
                return plainGenericContext.offset == genericContext.offset
                    && plainGenericContext.size == genericContext.size
                    && plainGenericContext.header.offset == genericContext.header.offset
                    && plainGenericContext.header.layout.numParams == genericContext.header.layout.numParams
                    && plainGenericContext.header.layout.numRequirements == genericContext.header.layout.numRequirements
                    && plainGenericContext.header.layout.numKeyArguments == genericContext.header.layout.numKeyArguments
                    && plainGenericContext.header.layout.flags == genericContext.header.layout.flags
                    && plainGenericContext.parameters.map(\.offset) == genericContext.parameters.map(\.offset)
                    && plainGenericContext.requirements.map(\.offset) == genericContext.requirements.map(\.offset)
                    && plainGenericContext.depth == genericContext.depth
            }
        }
    }

    /// Reads a context descriptor's generic context again through the
    /// initializer and checks it lands on the same record — for the contexts
    /// whose generic context has the plain header (extensions, anonymous
    /// contexts, opaque types).
    func describeGenericContextInitializer(
        _ genericContext: TargetGenericContext<GenericContextDescriptorHeader>?,
        of descriptor: some ContextDescriptorProtocol
    ) throws -> ABIRecord? {
        guard let genericContext else { return nil }
        let initializedAgain: TargetGenericContext<GenericContextDescriptorHeader> = try TargetGenericContext.init(contextDescriptor: descriptor, in: context)
        return makeRecord("TargetGenericContext.init(contextDescriptor:in:)", at: initializedAgain.offset) { record in
            record.value("readsTheSameRecord") {
                initializedAgain.offset == genericContext.offset
                    && initializedAgain.size == genericContext.size
                    && initializedAgain.depth == genericContext.depth
                    && initializedAgain.parameters.map(\.offset) == genericContext.parameters.map(\.offset)
                    && initializedAgain.requirements.map(\.offset) == genericContext.requirements.map(\.offset)
            }
        }
    }

    // MARK: - Headers

    func describe(_ header: GenericContextDescriptorHeader) -> ABIRecord {
        makeRecord("GenericContextDescriptorHeader", at: header.offset) { record in
            record.position("offset") { header.offset }
            record.layout { header.layout }
            record.value("flags") { describe(header.layout.flags) }
        }
    }

    /// A header of another shape — a type's, which leads with its metadata
    /// instantiation cache and pattern.
    func describeGenericContextDescriptorHeader(_ header: some GenericContextDescriptorHeaderProtocol) -> ABIRecord {
        makeRecord(String(describing: type(of: header)), at: header.offset) { record in
            record.position("offset") { header.offset }
            record.layout { header.layout }
            record.value("flags") { describe(header.layout.flags) }
        }
    }

    func describe(_ flags: GenericContextDescriptorFlags) -> ABIRecord {
        makeRecord("GenericContextDescriptorFlags", at: nil) { record in
            record.bits("rawValue") { flags.rawValue }
            record.value("hasTypePacks") { flags.contains(GenericContextDescriptorFlags.hasTypePacks) }
            record.value("hasConditionalInvertedProtocols") { flags.contains(GenericContextDescriptorFlags.hasConditionalInvertedProtocols) }
            record.value("hasValues") { flags.contains(GenericContextDescriptorFlags.hasValues) }
            record.value("initializedFromRawValueIsEqual") { GenericContextDescriptorFlags(rawValue: flags.rawValue) == flags }
        }
    }

    // MARK: - Parameters

    func describe(_ parameter: GenericParamDescriptor) -> ABIRecord {
        makeRecord("GenericParamDescriptor", at: parameter.offset) { record in
            record.position("offset") { parameter.offset }
            record.layout { parameter.layout }
            record.described("kind") { parameter.kind }
            record.value("hasKeyArgument") { parameter.hasKeyArgument }
        }
    }

    // MARK: - Requirements

    func describe(_ requirement: GenericRequirementDescriptor) -> ABIRecord {
        makeRecord("GenericRequirementDescriptor", at: requirement.offset) { record in
            record.position("offset") { requirement.offset }
            record.value("layout.flags") { describe(requirement.layout.flags) }
            record.value("paramMangledName") { describe(try requirement.paramMangledName(in: context)) }
            record.field("content") {
                guard let content = requirement.content else { return .absent }
                switch content {
                case .type:
                    return .text("type")
                case .protocol:
                    return .text("protocol")
                case .layout(let layoutKind):
                    return .text("layout \(layoutKind)")
                case .conformance:
                    return .text("conformance")
                case .invertedProtocols(let invertedProtocols):
                    return .record(describe(invertedProtocols))
                }
            }
            record.field("resolvedContent") { describeResolvedContent(try requirement.resolvedContent(in: context)) }
            // `type(in:)` reads the content as a type whatever the kind; for
            // a type requirement it is the resolved content above.
            record.value("typeIsTheResolvedContent") { () throws -> Bool? in
                guard case .type? = requirement.content else { return nil }
                guard case .type(let resolvedType) = try requirement.resolvedContent(in: context) else { return false }
                return try requirement.type(in: context) == resolvedType
            }
            record.value("isContentEqualToItself") { requirement.isContentEqual(to: requirement, in: context) }
            record.child { describe(try GenericRequirement(descriptor: requirement, in: context)) }
        }
    }

    func describe(_ requirement: GenericRequirement) -> ABIRecord {
        makeRecord("GenericRequirement", at: requirement.descriptor.offset) { record in
            record.position("descriptor") { requirement.descriptor.offset }
            record.value("paramManagledNameIsTheDescriptors") {
                try requirement.paramManagledName == requirement.descriptor.paramMangledName(in: context)
            }
            record.value("contentIsTheDescriptors") {
                try requirement.content == requirement.descriptor.resolvedContent(in: context)
            }
            record.value("initializedAgainIsEqual") {
                let initializedAgain = try GenericRequirement(descriptor: requirement.descriptor, in: context)
                return initializedAgain.paramManagledName == requirement.paramManagledName && initializedAgain.content == requirement.content
            }
        }
    }

    private func describeResolvedContent(_ content: ResolvedGenericRequirementContent) -> ABIRecordValue {
        switch content {
        case .type(let mangledName):
            return .record(describe(mangledName))
        case .protocol(let protocolReference):
            // The loaded image reads an Objective-C protocol through the slot
            // the runtime points at its one copy of the protocol — often a
            // heap allocation, with no symbol — where the file reads the
            // image's own `__OBJC_PROTOCOL_$_…` record; both name it alike.
            if case .element(.objc(let objectiveCProtocolPrefix)) = protocolReference {
                do {
                    return .text("objc protocol \(try objectiveCProtocolPrefix.name(in: context))")
                } catch {
                    return .failure(String(describing: error))
                }
            }
            return referenceValueNamingOtherImages(protocolReference) { protocolDescriptor in
                switch protocolDescriptor {
                case .swift(let swiftProtocolDescriptor):
                    return swiftProtocolDescriptor.offset
                case .objc(let objectiveCProtocolPrefix):
                    return objectiveCProtocolPrefix.offset
                }
            }
        case .layout(let layoutKind):
            return .text("layout \(layoutKind)")
        case .conformance(let conformanceDescriptor):
            return .position(conformanceDescriptor.offset)
        case .invertedProtocols(let invertedProtocols):
            return .record(describe(invertedProtocols))
        }
    }

    func describe(_ flags: GenericRequirementFlags) -> ABIRecord {
        makeRecord("GenericRequirementFlags", at: nil) { record in
            record.bits("rawValue") { flags.rawValue }
            record.described("kind") { flags.kind }
            record.value("isPackRequirement") { flags.contains(GenericRequirementFlags.isPackRequirement) }
            record.value("hasKeyArgument") { flags.contains(GenericRequirementFlags.hasKeyArgument) }
            record.value("isValueRequirement") { flags.contains(GenericRequirementFlags.isValueRequirement) }
            record.value("initializedFromRawValueIsEqual") { GenericRequirementFlags(rawValue: flags.rawValue) == flags }
        }
    }

    func describe(_ invertedProtocols: GenericRequirementContent.InvertedProtocols) -> ABIRecord {
        makeRecord("InvertedProtocols", at: nil) { record in
            record.value("genericParamIndex") { invertedProtocols.genericParamIndex }
            record.bits("protocols") { invertedProtocols.protocols.rawValue }
        }
    }

    func describe(_ count: InvertibleProtocolsRequirementCount) -> ABIRecord {
        makeRecord("InvertibleProtocolsRequirementCount", at: nil) { record in
            record.value("rawValue") { count.rawValue }
            record.value("initializedFromRawValueIsEqual") { InvertibleProtocolsRequirementCount(rawValue: count.rawValue).rawValue == count.rawValue }
        }
    }

    // MARK: - Packs and values

    func describe(_ header: GenericPackShapeHeader) -> ABIRecord {
        makeRecord("GenericPackShapeHeader", at: header.offset) { record in
            record.position("offset") { header.offset }
            record.layout { header.layout }
        }
    }

    func describe(_ packShape: GenericPackShapeDescriptor) -> ABIRecord {
        makeRecord("GenericPackShapeDescriptor", at: packShape.offset) { record in
            record.position("offset") { packShape.offset }
            record.layout { packShape.layout }
            record.described("kind") { packShape.kind }
        }
    }

    func describe(_ header: GenericValueHeader) -> ABIRecord {
        makeRecord("GenericValueHeader", at: header.offset) { record in
            record.position("offset") { header.offset }
            record.layout { header.layout }
        }
    }

    func describe(_ value: GenericValueDescriptor) -> ABIRecord {
        makeRecord("GenericValueDescriptor", at: value.offset) { record in
            record.position("offset") { value.offset }
            record.layout { value.layout }
            record.described("type") { value.type }
        }
    }

    // MARK: - Position lists

    private static func positionList<Element>(_ elements: [Element], _ position: (Element) -> Int) -> ABIRecordValue {
        .list(elements.map { .position(position($0)) })
    }

    private static func positionLists<Element>(_ levels: [[Element]], _ position: (Element) -> Int) -> ABIRecordValue {
        .list(levels.map { positionList($0, position) })
    }
}
