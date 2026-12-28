import SwiftDeclaration

/// One block of an entry's interface: a definition printed at the top level.
///
/// A host that specializes a generic type wraps the specialized definition in
/// ``type(_:)`` itself; no catalog lists it.
public enum SwiftInterfaceDefinition: Sendable {
    case type(TypeDefinition)
    /// Printed with its default implementations after it when
    /// `printsDefaultImplementationExtensionsAfterDeclaration` says so; the
    /// catalog lists them as blocks of their own otherwise.
    case `protocol`(ProtocolDefinition)
    case `extension`(ExtensionDefinition)
    /// Printed with its default implementations after it.
    case objcProtocol(ObjCProtocolDefinition)
    /// `extension Class: P {}`, from a category of the image.
    /// `isNotExported` when the exported-only filter leaves the conformance
    /// out: the class is a type of the image that is not exported, or every
    /// protocol the category adopts is an `@objc` protocol of the image that
    /// is not — a private one.
    case objcCategoryConformance(ObjCCategoryConformance, isNotExported: Bool)
}

extension SwiftInterfaceDefinition {
    /// What an event about the block names it by.
    package var printingContext: SwiftIndexEvents.PrintingContext {
        switch self {
        case .type(let typeDefinition): .init(name: typeDefinition.typeName.name, kind: .type)
        case .protocol(let protocolDefinition): .init(name: protocolDefinition.protocolName.name, kind: .protocol)
        case .extension(let extensionDefinition): .init(name: extensionDefinition.extensionName.name, kind: .extension)
        case .objcProtocol(let objcProtocolDefinition): .init(name: objcProtocolDefinition.protocolName.name, kind: .protocol)
        case .objcCategoryConformance(let conformance, _): .init(name: conformance.extendedTypeName.name, kind: .extension)
        }
    }
}
