import MachOSwiftSection
@_spi(Internals) import Demangling

/// The Swift type of an `@objc @implementation` stored property, read off
/// the Objective-C side once the image no longer carries the property's
/// field-offset symbol (evolution proposal `objc-ivar-type-recovery`).
///
/// The compiler writes a stored property's ivar encoding in one of three
/// ways (`buildIvar` in IRGen's `GenClass.cpp`): empty when the property is
/// not `@objc`; `?` when its type is bridged to a separate Objective-C type;
/// and otherwise the property type's own encoding — which it only writes for
/// a type Objective-C represents as it is (`isTriviallyRepresentableIn`), so
/// that Objective-C type IS the Swift type. A `?` ivar's Swift type is the
/// bridged form of the Objective-C property synthesized on it, whose `T`
/// attribute the same function encodes. Neither says whether an object is
/// optional, so a type that can be `nil` reads `T!`, as ClangImporter spells
/// an unannotated declaration — `T?` for a `weak` property, which must be
/// optional.
package struct ObjCInstanceVariableSwiftType {
    /// Where the type was read.
    package enum Source: Sendable, Hashable {
        /// The ivar's own type encoding.
        case instanceVariableEncoding
        /// The `T` attribute of the Objective-C property synthesized on the
        /// ivar, for an ivar the compiler marked `?`.
        case objcProperty
    }

    /// The property's `Type` node, its unknown nullability spelled.
    package let typeNode: Node
    package let source: Source
    /// The Objective-C type the Swift type was read from, which tells a
    /// printer when the type is a C primitive it may spell otherwise.
    package let encodedType: ObjCEncodedType
    /// The Objective-C property offers no setter.
    package let isReadOnly: Bool
    /// The Objective-C property is `weak` — or `unowned(unsafe)`: the
    /// compiler marks both `W` (`ambiguity`).
    package let isWeak: Bool
    /// What the Objective-C side leaves open, and nothing else in the binary
    /// settles: the declaration prints the common reading, and says what
    /// else it may be.
    package let ambiguity: Ambiguity?

    /// Two declarations the compiler gives the same Objective-C property and
    /// ivar (`GenClass.cpp`, 2026-11-29 codebase audit, finding 2).
    ///
    /// The other reading is `unowned(unsafe)`: what a header's
    /// `unsafe_unretained` (or `assign`) class property imports as, and so
    /// the one an `@implementation` body must declare. A plain `unowned` does
    /// not match any header property.
    package enum Ambiguity: Sendable, Hashable {
        /// `W` marks a `weak` and an `unowned(unsafe)` property alike, and
        /// both store their class under a `?` ivar. Read as the common
        /// `weak`, an `unowned(unsafe) var label: NSString` printed as `weak
        /// var label: NSString?`.
        case weakOrUnownedUnsafe
        /// A `?` ivar under a read-only class property: a bridged value
        /// (`let label: String`), or the class held `unowned(unsafe)` — its
        /// storage is marked `?` too, and a read-only property carries no
        /// `W`. Read as the common bridging, an `unowned(unsafe) let label:
        /// NSString` printed as `let label: String!`. `className` is the
        /// class, `nil` for `id`.
        case bridgedValueOrUnownedUnsafeClass(className: String?)
    }

    /// The type of `instanceVariable`, given the Objective-C property
    /// synthesized on it (`ObjCImplementationClassFacts.objcProperty(storedIn:swiftPropertyName:)`);
    /// `nil` when the Objective-C side does not say.
    package init?(instanceVariable: ObjCImplementationClassFacts.InstanceVariable, objcProperty: ObjCImplementationClassFacts.Property?, in machO: some MachOSwiftSectionRepresentableWithCache) {
        let importedTypes = ObjCImportedTypes(machO: machO)
        let isWeak = objcProperty?.isWeak ?? false
        let encodedType: ObjCEncodedType
        let typeNode: Node
        // An empty encoding: the property is not `@objc`, and nothing in the
        // binary says what its type is.
        guard instanceVariable.isObjCVisible else { return nil }
        if instanceVariable.typeEncoding == "?" {
            // Bridged: the Objective-C property says to what. A `weak`
            // property's storage is marked `?` whatever its class, and
            // `weak` holds only a class, which no bridging changes.
            guard let objcProperty,
                  let propertyType = ObjCTypeEncodingParser.propertyType(fromAttributes: objcProperty.attributes),
                  let propertyTypeNode = isWeak
                  ? importedTypes.triviallyRepresentedTypeNode(propertyType, position: .weakStorage)
                  : importedTypes.bridgedTypeNode(propertyType, position: .topLevel)
            else { return nil }
            encodedType = propertyType
            typeNode = propertyTypeNode
            self.source = .objcProperty
        } else {
            guard let instanceVariableType = ObjCTypeEncodingParser.type(from: instanceVariable.typeEncoding),
                  let instanceVariableTypeNode = importedTypes.triviallyRepresentedTypeNode(instanceVariableType, position: isWeak ? .weakStorage : .topLevel)
            else { return nil }
            encodedType = instanceVariableType
            typeNode = instanceVariableTypeNode
            self.source = .instanceVariableEncoding
        }
        self.typeNode = typeNode
        self.encodedType = encodedType
        self.isReadOnly = objcProperty?.isReadOnly ?? false
        self.isWeak = isWeak
        if isWeak {
            self.ambiguity = .weakOrUnownedUnsafe
        } else if source == .objcProperty, isReadOnly, instanceVariable.size == MemoryLayout<UnsafeRawPointer>.size,
                  case .object(let className, let protocolNames) = encodedType, protocolNames.isEmpty {
            // `unowned(unsafe)` storage is one pointer: a bridged value that
            // takes more (`String`, `Any`) is no such property.
            self.ambiguity = .bridgedValueOrUnownedUnsafeClass(className: className)
        } else {
            self.ambiguity = nil
        }
    }

    /// What a comment beside the declaration printed for the property `name`
    /// says the Objective-C side reads the same as — `or unowned(unsafe) var
    /// label: NSObject: …` — so that dump and interface word it alike. `nil`
    /// when nothing is left open.
    package func alternativeDeclarationNote(named name: String) -> String? {
        let alternativeDeclaration: String
        switch ambiguity {
        case .weakOrUnownedUnsafe:
            alternativeDeclaration = "unowned(unsafe) var \(name): \(Self.className(of: encodedType))"
        case .bridgedValueOrUnownedUnsafeClass(let className):
            alternativeDeclaration = "unowned(unsafe) let \(name): \(className ?? "AnyObject")"
        case nil:
            return nil
        }
        return "or \(alternativeDeclaration): the Objective-C property reads the same for both"
    }

    /// The class an object encoding names, `AnyObject` for `id`.
    private static func className(of encodedType: ObjCEncodedType) -> String {
        guard case .object(let className?, _) = encodedType else { return "AnyObject" }
        return className
    }
}
