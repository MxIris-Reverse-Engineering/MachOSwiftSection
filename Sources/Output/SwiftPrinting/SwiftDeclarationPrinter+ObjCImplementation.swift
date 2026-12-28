import SwiftDeclaration
import SwiftDeclarationRendering
import Demangling
import Semantic
@_spi(Internals) import SwiftInspection
import SwiftObjCInterop
import OutputTransformer
import ObjCOutputTransformer

// The interface-side rendering of an `@objc @implementation` class's stored
// properties (evolution proposal `objc-implementation-class-recognition`).
// The header attribute itself is emitted by `printExtensionHeader`.

/// The field-offset comment of an `@objc @implementation` stored property:
/// the REAL offset from the ObjC ivar list, through the configured field
/// offset template when one is set — the same slot `FieldLayoutRenderer`
/// feeds for a Swift class's fields.
struct ObjCImplementationFieldOffsetComment: SemanticStringComponent {
    let instanceVariable: ObjCImplementationClassFacts.InstanceVariable
    let emit: Bool
    let transformer: FieldOffsetTransformer?
    let marksStructure: Bool

    package func buildComponents() -> [AtomicComponent] {
        guard emit else { return [] }
        if let transformer {
            let output = transformer((instanceVariable.offset, instanceVariable.offset + instanceVariable.size))
            return StructuredComment.printedTemplate(output, markingStructure: marksStructure, as: .fieldOffset).components
        }
        return StructuredComment.fieldOffset(instanceVariable.offset).atoms(markingStructure: marksStructure, as: .fieldOffset)
    }
}

extension SwiftDeclarationPrinter {
    /// A member built from accessor symbols that the ObjC ivar list shows to
    /// be STORED: rendered as `var name: Type` (no accessor block), the type
    /// taken from the field-offset symbol when it survived and from the
    /// accessor otherwise. `objcProperty` is the Objective-C property it is
    /// exposed as, if any: it makes the property `var` when the class offers
    /// Objective-C a setter whose Swift symbol `-O` inlined away, and `weak`
    /// when it is one (evolution proposal `swift-first-imported-declarations`).
    @SemanticStringBuilder
    func printObjCImplementationStoredProperty(_ variable: VariableDefinition, storage: ObjCImplementationClassFacts.InstanceVariable, objcProperty: ObjCImplementationClassFacts.Property?, level: Int) async -> SemanticString {
        await dispatchingCatchedThrowing(.init(name: variable.name, kind: .variable)) {
            try await printThrowingObjCImplementationStoredProperty(variable, storage: storage, objcProperty: objcProperty, level: level)
        }
    }

    @SemanticStringBuilder
    func printThrowingObjCImplementationStoredProperty(_ variable: VariableDefinition, storage: ObjCImplementationClassFacts.InstanceVariable, objcProperty: ObjCImplementationClassFacts.Property?, level: Int) async throws -> SemanticString {
        try await printUnderObjCVerdicts(of: variable.resolvedObjCMemberFacts(trustingSelectorNameEvidence:)) { objcFacts in
            objcAttributes(objcFacts, accessLevel: variable.accessLevel)
            let isLazy = storage.lazyPropertyName != nil
            // A lazy var renders as a Swift type's own lazy field does: the
            // getter's caller-facing type, not its storage's `Optional`.
            let declaredTypeNode = WrappedPropertyRecovery.declaredTypeNode(of: variable)
            let typeNode = isLazy
                ? declaredTypeNode ?? storage.swiftTypeNode?.materialize()
                : storage.swiftTypeNode?.materialize() ?? declaredTypeNode
            if isLazy {
                Keyword(.lazy)
                Space()
                Keyword(.var)
            } else if objcProperty?.isWeak == true {
                // `W` marks a `weak` and an `unowned(unsafe)` property alike
                // — the header's `weak` and `unsafe_unretained` — and the
                // type tells them apart: `weak` holds only an `Optional`.
                // Either is a `var`, settable or not.
                if typeNode.map(Self.isOptionalType) == false {
                    Keyword(.unowned)
                    Standard("(")
                    Keyword(.unsafe)
                    Standard(")")
                } else {
                    Keyword(.weak)
                }
                Space()
                Keyword(.var)
            } else {
                // A stored property with no setter symbol and no Objective-C
                // setter was declared `let`.
                let isSettable = variable.hasSetter || objcProperty.map { !$0.isReadOnly } == true
                Keyword(isSettable ? .var : .let)
            }
            Space()
            MemberDeclaration(variable.name)
            Standard(":")
            Space()
            if let typeNode {
                try await printThrowingType(typeNode, isProtocol: false, level: level)
            } else {
                comment(.inlineNote("type not recoverable"), as: .note)
            }
        }
    }

    /// Whether `typeNode` is an `Optional`, sugared or not.
    static func isOptionalType(_ typeNode: Node) -> Bool {
        let node = typeNode.kind == .type ? (typeNode.firstChild ?? typeNode) : typeNode
        switch node.kind {
        case .sugaredOptional:
            return true
        case .boundGenericEnum:
            return node.firstChild.flatMap { NodeTypeNaming.nominalQualifiedName(of: $0) } == "Swift.Optional"
        default:
            return false
        }
    }

    /// The ivars no member definition accounts for — their accessor symbols
    /// were stripped, or they never had any. One with a field-offset symbol
    /// still renders as a declaration (the symbol carries name and type); one
    /// without renders as an honest comment naming what the binary does say
    /// (ObjC name, offset, size, encoding) rather than a fabricated type.
    ///
    /// Before falling back to the comment, the Objective-C side is asked for
    /// the Swift type: a complete ivar encoding is the Swift type itself, and
    /// a `?` one the bridged form of the Objective-C property synthesized on
    /// the ivar (`ObjCInstanceVariableSwiftType`, evolution proposal
    /// `objc-ivar-type-recovery`).
    ///
    /// `standIns` replace that comment with a declaration the Objective-C side
    /// gives, keyed by the ivar's identity: the Generated Interface prints the
    /// Objective-C property synthesized on the ivar as Swift imports it,
    /// whose type is the one Objective-C sees (evolution proposal
    /// `swift-first-imported-declarations`). The Swift interface passes none —
    /// that type is not the Swift property's.
    @SemanticStringBuilder
    func renderUnrepresentedObjCImplementationInstanceVariables(_ extensionDefinition: ExtensionDefinition, level: Int, standIns: [ObjectIdentifier: ObjCImportedMemberDefinition] = [:]) async -> SemanticString {
        let instanceVariables = extensionDefinition.unrepresentedObjCImplementationInstanceVariables
        if !instanceVariables.isEmpty {
            let accessLevelRecovery = AccessLevelRecovery(in: machO)
            await MemberList(level: level) {
                for instanceVariable in instanceVariables {
                    let accessLevel = accessLevelRecovery?.accessLevel(ofPropertyStoredIn: instanceVariable, in: machO).level
                    await memberRegion(memberIdentifier(of: instanceVariable)) {
                        await Rows(level: level) {
                            optionalContent(.printFieldOffset) {
                                ObjCImplementationFieldOffsetComment(instanceVariable: instanceVariable, emit: true, transformer: configuration.fieldOffsetTransformer, marksStructure: marksCommentStructure)
                            }
                            if let standIn = standIns[ObjectIdentifier(instanceVariable)] {
                                await printObjCImportedMember(standIn, level: level)
                            } else if let typeNode = instanceVariable.swiftTypeNode, let propertyName = instanceVariable.swiftPropertyName {
                                for accessLevelComment in accessLevelComments(for: accessLevel) {
                                    accessLevelComment
                                }
                                SemanticString {
                                    accessLevelKeyword(accessLevel)
                                    // With no getter joined, a `lazy var`'s storage
                                    // type is the honest fallback, as for a Swift
                                    // type's own lazy field.
                                    if let lazyPropertyName = instanceVariable.lazyPropertyName {
                                        Keyword(.lazy)
                                        Space()
                                        Keyword(.var)
                                        Space()
                                        MemberDeclaration(lazyPropertyName)
                                    } else {
                                        Keyword(.var)
                                        Space()
                                        MemberDeclaration(propertyName)
                                    }
                                    Standard(":")
                                    Space()
                                }
                                await printType(typeNode.materialize(), isProtocol: false, level: level)
                            } else if let recoveredType = recoveredSwiftType(of: instanceVariable, in: extensionDefinition) {
                                for accessLevelComment in accessLevelComments(for: accessLevel) {
                                    accessLevelComment
                                }
                                // One row: `Rows` puts each component on a line of its own.
                                await recoveredStoredPropertyDeclaration(named: instanceVariable.name, type: recoveredType, accessLevel: accessLevel, level: level)
                            } else {
                                comment(.note(Self.unrecoverableStoredPropertyComment(for: instanceVariable)), as: .note)
                            }
                        }
                    }
                }
            }
        }
    }

    /// The Swift type the Objective-C side gives `instanceVariable`, or `nil`
    /// when it gives none. An unnamed ivar names no property to declare.
    private func recoveredSwiftType(of instanceVariable: ObjCImplementationClassFacts.InstanceVariable, in extensionDefinition: ExtensionDefinition) -> ObjCInstanceVariableSwiftType? {
        guard !instanceVariable.name.isEmpty, let facts = extensionDefinition.objcImplementation else { return nil }
        let objcProperty = facts.objcProperty(storedIn: instanceVariable, swiftPropertyName: instanceVariable.swiftPropertyName ?? instanceVariable.name)
        return ObjCInstanceVariableSwiftType(instanceVariable: instanceVariable, objcProperty: objcProperty, in: machO)
    }

    /// `[weak] var|let name: Type` for a stored property whose type the
    /// Objective-C side gave. With an Objective-C property, `readonly` makes
    /// it a `let`; with none, nothing says it cannot be set.
    @SemanticStringBuilder
    private func recoveredStoredPropertyDeclaration(named name: String, type recoveredType: ObjCInstanceVariableSwiftType, accessLevel: RecoveredAccessLevel?, level: Int) async -> SemanticString {
        accessLevelKeyword(accessLevel)
        if recoveredType.isWeak {
            Keyword(.weak)
            Space()
            Keyword(.var)
        } else {
            Keyword(recoveredType.isReadOnly ? .let : .var)
        }
        Space()
        MemberDeclaration(name)
        Standard(":")
        Space()
        if let replacement = cTypeReplacement(for: recoveredType.encodedType) {
            TypeName(kind: .other, replacement)
        } else {
            await printType(recoveredType.typeNode, isProtocol: false, level: level)
        }
        // `weak` and `unowned(unsafe)`, or a bridged value and an
        // `unowned(unsafe)` class, read the same on the Objective-C side:
        // say what else it may be.
        if let alternativeNote = recoveredType.alternativeDeclarationNote(named: name) {
            Space()
            comment(.inlineNote(alternativeNote), as: .note)
        }
    }

    /// The configuration's spelling for `type` when it is a C primitive one
    /// of its C type replacements names (`double` → `CGFloat`), as an
    /// Objective-C header spells it with the same replacements.
    private func cTypeReplacement(for type: ObjCEncodedType) -> String? {
        let pattern: Transformer.CType.Pattern? = switch type {
        case .character: .char
        case .unsignedCharacter: .uchar
        case .short: .short
        case .unsignedShort: .ushort
        case .int: .int
        case .unsignedInt: .uint
        case .long: .long
        case .unsignedLong: .ulong
        case .longLong: .longLong
        case .unsignedLongLong: .ulongLong
        case .float: .float
        case .double: .double
        case .longDouble: .longDouble
        default: nil
        }
        guard let pattern, let replacement = configuration.cTypeReplacements[pattern], !replacement.isEmpty else { return nil }
        return replacement
    }

    static func unrecoverableStoredPropertyComment(for instanceVariable: ObjCImplementationClassFacts.InstanceVariable) -> String {
        let name = instanceVariable.name.isEmpty ? "<unnamed ivar>" : instanceVariable.name
        return "stored property \(name): Swift type not recoverable (ObjC ivar, offset 0x\(String(instanceVariable.offset, radix: 16)), size \(instanceVariable.size), encoding \"\(instanceVariable.typeEncoding)\")"
    }
}
