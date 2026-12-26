import Foundation
import MachOSwiftSection
@_spi(Internals) import Demangling

/// A type a thunk computes, written as what the instructions *say* rather
/// than as an address: which argument it started from, which accessor it
/// called with which arguments.
///
/// This is what lets a type-construction thunk be read without executing it.
/// Every call such a thunk makes is one of a handful of runtime entry points
/// whose meaning is type-level — "the metadata of `Foo` for these arguments",
/// "the witness table for this conformance" — so the result can be written
/// down as a term over those calls and turned into a demangling tree
/// afterwards, with the thunk's own generic arguments still symbolic.
public indirect enum ThunkTypeExpression: Sendable, Hashable {
    /// The `index`-th word of the argument buffer the thunk was handed: its
    /// owner's `index`-th key generic argument (parameters first, witness
    /// tables after, the order `enumerateGenericSignatureRequirements` emits
    /// and the runtime's generic-argument layout stores).
    case argument(index: Int)

    /// Metadata materialized as a constant address — an `adrp` / `add` onto a
    /// `…VN` record.
    case constantMetadata(address: UInt64)

    /// The result of calling the metadata accessor at `accessorAddress` with
    /// these type arguments; witness-table arguments are already dropped, in
    /// the accessor's own argument order.
    case bound(accessorAddress: UInt64, typeArguments: [ThunkTypeExpression])

    /// A type instantiated from a mangled name the thunk points at
    /// (`__swift_instantiateConcreteTypeFromMangledNameV2`). The addresses are
    /// what the thunk passed in `x0` and `x1`; the reader finds the mangled
    /// name's relative pointer among them.
    case instantiatedFromMangledName(argumentAddresses: [UInt64])

    /// The type a metadata accessor's own symbol spells: a lazily specialized
    /// accessor such as `$s15Synchronization5MutexVyShySSGGMa` is emitted per
    /// image for one concrete instantiation (`Mutex<Set<String>>`), takes no
    /// arguments, and carries the whole type in its name. The symbol name is
    /// kept rather than a tree so the expression stays `Hashable`; the node
    /// builder demangles it.
    case namedByAccessorSymbol(symbolName: String)

    /// The opaque type `swift_getOpaqueTypeMetadata2` returns: the
    /// `ordinal`-th `some` result of the declaration the descriptor belongs
    /// to, for these type arguments (witness tables already dropped, in the
    /// descriptor's key-argument order).
    case opaqueType(descriptor: OpaqueTypeDescriptorReference, ordinal: Int, typeArguments: [ThunkTypeExpression])

    /// The type a metadata symbol names: a GOT slot bound to `$sSiN`
    /// (`type metadata for Swift.Int`), or to one of the runtime's full
    /// metadata records (`$sytN`) read at its address point. The symbol name
    /// is kept rather than a tree so the expression stays `Hashable`; the
    /// node builder demangles it.
    case namedByMetadataSymbol(symbolName: String)

    /// The function type `swift_getFunctionTypeMetadata*` or
    /// `swift_getExtendedFunctionTypeMetadata` returns.
    case function(FunctionType)

    /// The associated type `swift_getAssociatedTypeWitness` returns: the
    /// member the descriptor names, of a type that is itself a generic
    /// parameter or another associated type — `A.Element`,
    /// `A.Inner.Leaf`.
    case associatedType(of: ThunkTypeExpression, descriptor: AssociatedTypeDescriptorReference)

    /// The tuple type `swift_getTupleTypeMetadata*` returns, its elements in
    /// order. Never fewer than two: the compiler builds `()` and a
    /// one-element tuple without calling the runtime.
    case tuple([TupleElement])

    /// The Objective-C class `swift_getObjCClassMetadata` wraps, by the
    /// name the Objective-C runtime knows it by: `NSObject`,
    /// `OS_dispatch_queue`, or a Swift class's `_TtC…` mangling.
    case objCClass(runtimeName: String)

    /// A function type as the runtime's function type metadata records it,
    /// holding only what its flag words say and every one of those
    /// understood: a flags word with a bit this does not know never becomes
    /// one.
    public struct FunctionType: Sendable, Hashable {
        /// The calling convention, the flags word's `convention` field.
        public enum Representation: Sendable, Hashable {
            /// A Swift closure; `isEscaping` is false for a non-escaping
            /// parameter's type.
            case swift(isEscaping: Bool)
            /// `@convention(block)`.
            case block
            /// `@convention(thin)`.
            case thin
            /// `@convention(c)`.
            case cFunctionPointer
        }

        /// Where the function runs.
        public enum Isolation: Sendable, Hashable {
            case nonisolated
            /// `@MainActor` and every other global actor.
            case globalActor(ThunkTypeExpression)
            /// `@isolated(any)`.
            case isolatedAny
            /// `nonisolated(nonsending)`.
            case nonisolatedNonsending
        }

        /// Whether and what the function throws.
        public enum Throwing: Sendable, Hashable {
            case nonthrowing
            /// `throws`.
            case untyped
            /// `throws(Failure)`.
            case typed(ThunkTypeExpression)
        }

        /// One parameter, with what its parameter flags word says about it.
        public struct Parameter: Sendable, Hashable {
            public var type: ThunkTypeExpression
            public var ownership: FunctionParameterOwnership
            /// `T...`.
            public var isVariadic: Bool
            /// `@autoclosure`.
            public var isAutoclosure: Bool
            /// `isolated`.
            public var isIsolated: Bool
            /// `sending`.
            public var isSending: Bool

            public init(
                type: ThunkTypeExpression,
                ownership: FunctionParameterOwnership = .default,
                isVariadic: Bool = false,
                isAutoclosure: Bool = false,
                isIsolated: Bool = false,
                isSending: Bool = false
            ) {
                self.type = type
                self.ownership = ownership
                self.isVariadic = isVariadic
                self.isAutoclosure = isAutoclosure
                self.isIsolated = isIsolated
                self.isSending = isSending
            }
        }

        public var representation: Representation
        public var parameters: [Parameter]
        public var result: ThunkTypeExpression
        /// `@Sendable`.
        public var isSendable: Bool
        /// `async`.
        public var isAsync: Bool
        public var throwing: Throwing
        public var isolation: Isolation
        /// A `sending` result.
        public var hasSendingResult: Bool

        public init(
            parameters: [Parameter],
            result: ThunkTypeExpression,
            representation: Representation = .swift(isEscaping: true),
            isSendable: Bool = false,
            isAsync: Bool = false,
            throwing: Throwing = .nonthrowing,
            isolation: Isolation = .nonisolated,
            hasSendingResult: Bool = false
        ) {
            self.parameters = parameters
            self.result = result
            self.representation = representation
            self.isSendable = isSendable
            self.isAsync = isAsync
            self.throwing = throwing
            self.isolation = isolation
            self.hasSendingResult = hasSendingResult
        }
    }

    /// One element of a tuple type: its label as the runtime's labels string
    /// spells it — `nil` for an element without one — and its type.
    public struct TupleElement: Sendable, Hashable {
        public var label: String?
        public var type: ThunkTypeExpression

        public init(label: String? = nil, type: ThunkTypeExpression) {
            self.label = label
            self.type = type
        }
    }

    /// Where an opaque type descriptor is: an address in the image, or a GOT
    /// slot that binds to another image's `…QOMQ` symbol by name.
    public enum OpaqueTypeDescriptorReference: Sendable, Hashable {
        case address(UInt64)
        case boundSymbol(name: String)
    }

    /// Where an associated type descriptor (`…Tl`) is: the symbol a GOT
    /// slot binds to — another image's protocol, `$s7ElementSciTl` — or one
    /// at an address in this image, kept with the symbol that names it
    /// there. A descriptor the image no longer has a symbol for — a
    /// statically linked library's, in a stripped app — is kept with the
    /// symbol the compiler would have named it with, spelled from the
    /// protocol descriptor whose requirement it is. The member's name is
    /// read from the symbol alone.
    public enum AssociatedTypeDescriptorReference: Sendable, Hashable {
        case boundSymbol(name: String)
        case address(UInt64, symbolName: String)

        /// The descriptor's symbol, as the bind or the symbol table spells it.
        public var symbolName: String {
            switch self {
            case .boundSymbol(let name): name
            case .address(_, let symbolName): symbolName
            }
        }
    }
}

/// What one slot of a metadata accessor's key-argument list carries.
public enum ThunkArgumentSlot: Sendable, Hashable {
    /// Type metadata — the slot that names something.
    case type
    /// A protocol witness table — needed by the runtime, not by a name.
    case witnessTable
    /// A shape class or a value argument; not named by this analysis.
    case other
}

/// What the function a thunk calls is, as far as the analysis needs to know.
public enum ThunkCallee: Sendable, Hashable {
    /// A nominal type's metadata accessor (`$s…Ma`): `(request, key arguments…)`,
    /// the arguments in `x1`–`x3` when there are at most three and otherwise
    /// in a buffer `x1` points at.
    case metadataAccessor(address: UInt64, argumentSlots: [ThunkArgumentSlot])
    /// `swift_getWitnessTable` — yields a witness table.
    case witnessTableLookup
    /// `__swift_instantiateConcreteTypeFromMangledNameV2` — yields the type a
    /// mangled name spells.
    case mangledNameInstantiation
    /// `swift_checkMetadataState(request, metadata)` — returns the metadata
    /// it was handed (completed), so for naming it is the identity on its
    /// second argument.
    case metadataStateCheck
    /// `__isPlatformVersionAtLeast` — the availability check; the branch
    /// structure around it is the shape recognizer's business.
    case availabilityCheck
    /// A metadata accessor whose symbol spells one concrete type (a lazily
    /// specialized `$sFoo<Int>Ma` local to the image): it takes no arguments
    /// and yields ``ThunkTypeExpression/namedByAccessorSymbol(symbolName:)``.
    /// Only ever produced for a symbol whose demangling is
    /// `type metadata accessor for <T>` with no generic parameter left in
    /// `T` — an *unbound* accessor's arguments come from its descriptor, not
    /// its name.
    case concreteTypeAccessor(symbolName: String)
    /// `swift_getOpaqueTypeMetadata2(request, arguments, descriptor, index)`
    /// (and `swift_getOpaqueTypeMetadata`, same arguments) — yields the
    /// opaque type the descriptor and index name, for the arguments in the
    /// buffer `x1` points at.
    case opaqueTypeMetadata
    /// One of the runtime entry points that instantiate a type from a mangled
    /// name — what the compiler's per-image copies of
    /// `__swift_instantiateConcreteTypeFromMangledName*` call. The evaluator
    /// does not model it (its name argument is computed with arithmetic it
    /// does not track); it exists so a copy whose symbol was stripped can be
    /// recognized by the call it makes.
    case typeByMangledNameInContext(TypeByMangledNameEntryPoint)
    /// One of the runtime's function type metadata entry points — yields
    /// ``ThunkTypeExpression/function(_:)`` when every word it is handed is
    /// understood.
    case functionTypeMetadata(FunctionTypeMetadataEntryPoint)
    /// `swift_getAssociatedTypeWitness(request, witnessTable, conformingType,
    /// requirementsBase, associatedType)` — yields
    /// ``ThunkTypeExpression/associatedType(of:descriptor:)`` when the
    /// conforming type in `x2` is a generic parameter or another associated
    /// type, and `x3` and `x4` are the requirements base and an associated
    /// type descriptor of one protocol.
    case associatedTypeWitness
    /// `swift_getAssociatedConformanceWitness(witnessTable, conformingType,
    /// associatedType, requirementsBase, associatedConformance)` — yields a
    /// witness table, which no name needs.
    case associatedConformanceWitness
    /// One of the runtime's tuple type metadata entry points — yields
    /// ``ThunkTypeExpression/tuple(_:)`` when every element is named and the
    /// labels string, when there is one, is a constant that labels exactly
    /// the elements.
    case tupleTypeMetadata(TupleTypeMetadataEntryPoint)
    /// `objc_opt_self`, and `swift_getInitializedObjCClass` on runtimes
    /// before it — realize the class object they are handed and return it,
    /// so for naming they are the identity on `x0`.
    case objCClassObject
    /// `swift_getObjCClassMetadata(theClass)` — yields
    /// ``ThunkTypeExpression/objCClass(runtimeName:)`` when `x0` is the
    /// class a slot binds to by its `_OBJC_CLASS_$_` symbol, or a class
    /// object in the image whose runtime name the environment reads.
    case objCClassMetadata
    /// Anything else. A branch whose result depends on it is not read.
    case unknown

    /// Which of the runtime's function type metadata entry points a call
    /// reaches: they take the parameters at different places.
    public enum FunctionTypeMetadataEntryPoint: Sendable, Hashable {
        /// `swift_getFunctionTypeMetadata0`…`3`: `(flags, parameters…,
        /// result)`, the parameters in `x1`… and the result in the register
        /// after them. These take no parameter flags.
        case parametersInRegisters(count: Int)
        /// `swift_getFunctionTypeMetadata(flags, parameters, parameterFlags,
        /// result)`: the parameters in a buffer `x1` points at, their flags
        /// in a constant array `x2` points at (null when there are none),
        /// the result in `x3`.
        case parameterBuffer
        /// `swift_getFunctionTypeMetadataGlobalActor(flags, diffKind,
        /// parameters, parameterFlags, result, globalActor)` — and the
        /// back-deployment shim a compatibility library links into an app,
        /// which reaches it through a slot `dlsym` fills once: a
        /// differentiability kind in `x1` (zero: not differentiable), the
        /// parameters in a buffer `x2` points at, their flags in a constant
        /// array `x3` points at (null when there are none), the result in
        /// `x4` and the global actor in `x5` (null for none).
        case globalActor
        /// `swift_getExtendedFunctionTypeMetadata`: ``globalActor``'s
        /// arguments, then the extended flags word in `w6` and the thrown
        /// error type in `x7` (null for none).
        case extended
    }

    /// Which of the runtime's tuple type metadata entry points a call
    /// reaches: they take the elements at different places.
    public enum TupleTypeMetadataEntryPoint: Sendable, Hashable {
        /// `swift_getTupleTypeMetadata2` / `3`: `(request, elements…,
        /// labels, proposedWitnesses)`, the elements in `x1`… and the labels
        /// string in the register after them (null for no labels).
        case elementsInRegisters(count: Int)
        /// `swift_getTupleTypeMetadata(request, flags, elements, labels,
        /// proposedWitnesses)`: the flags word in `x1` — the element count,
        /// and whether the labels string is a constant — the elements in a
        /// buffer `x2` points at, the labels string in `x3`.
        case elementBuffer
    }

    /// Which of the runtime's mangled-name entry points a call reaches: the
    /// two take their arguments at different registers.
    public enum TypeByMangledNameEntryPoint: Sendable, Hashable {
        /// `swift_getTypeByMangledNameInContext` and `…2`:
        /// `(name, length, generic environment, generic arguments)`.
        case inContext
        /// `swift_getTypeByMangledNameInContextInMetadataState` and `…2`:
        /// `(request, name, length, generic environment, generic arguments)`.
        case inMetadataState

        /// The registers that carry the generic environment and the generic
        /// arguments — both null in the copies, which instantiate a concrete
        /// type.
        public var genericEnvironmentRegisters: [ThunkRegister] {
            switch self {
            case .inContext: [ThunkRegister(number: 2), ThunkRegister(number: 3)]
            case .inMetadataState: [ThunkRegister(number: 3), ThunkRegister(number: 4)]
            }
        }
    }
}

/// A data symbol a slot binds to, or one at an address, as far as the
/// evaluator needs to know what it is.
public struct ThunkBoundDataSymbol: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        /// The `…N` a compiler emits for a nominal type: an alias of the
        /// metadata's address point itself.
        case typeMetadata
        /// One of the runtime's own full metadata records (`$sytN`, `$sypN`,
        /// `$syXlN`, `$sB…N`): the symbol is the record's start, and the
        /// address point is 8 bytes in.
        case fullTypeMetadata
        /// `…Tl`: an associated type's descriptor.
        case associatedTypeDescriptor
        /// `…TL`: the base a protocol's requirement descriptors are offsets from.
        case protocolRequirementsBaseDescriptor
        /// `_OBJC_CLASS_$_<runtime name>`.
        case objCClass
    }

    /// The symbol as the bind or the symbol table spells it — or, for a
    /// protocol requirement descriptor the image no longer has a symbol
    /// for, as the remangler spells the symbol the compiler names it with.
    public var name: String
    public var kind: Kind

    public init(name: String, kind: Kind) {
        self.name = name
        self.kind = kind
    }

    /// The prefixes an Objective-C class symbol starts with: as a bind
    /// spells it, and as a symbol table may.
    static let objCClassSymbolPrefixes = ["_OBJC_CLASS_$_", "OBJC_CLASS_$_"]

    /// The name the Objective-C runtime knows an `_OBJC_CLASS_$_<name>`
    /// symbol's class by; `nil` for any other kind, and for a symbol that
    /// is the prefix alone.
    var objCClassRuntimeName: String? {
        guard kind == .objCClass else { return nil }
        for prefix in Self.objCClassSymbolPrefixes where name.hasPrefix(prefix) {
            let runtimeName = name.dropFirst(prefix.count)
            return runtimeName.isEmpty ? nil : String(runtimeName)
        }
        return nil
    }

    /// How many bytes past the symbol the metadata's address point is, for
    /// the two metadata kinds; `nil` for the descriptors and classes, which
    /// are no type metadata a call takes.
    var metadataAddressPointOffset: Int64? {
        switch kind {
        case .typeMetadata: 0
        case .fullTypeMetadata: 8
        case .associatedTypeDescriptor, .protocolRequirementsBaseDescriptor, .objCClass: nil
        }
    }
}

/// What the symbols of the two protocol descriptors
/// `swift_getAssociatedTypeWitness` takes say: which protocol each belongs
/// to, and which member an associated type descriptor names — read from
/// their demangling, with or without the leading underscore a bind spells.
///
/// The text of the two cannot be compared: a requirements base mangles the
/// protocol first (`$s17RuntimeBuiltProbe13InnerProtocolTL`), an
/// associated type descriptor the member's name first
/// (`$s4Leaf17RuntimeBuiltProbe13InnerProtocolPTl`).
enum ProtocolDescriptorSymbols {
    /// The member an associated type descriptor (`…Tl`) names, and the
    /// protocol declaring it as the `type(protocol)` node the symbol
    /// demangles to; `nil` for any other symbol.
    static func associatedType(ofDescriptorNamed symbolName: String) -> (name: String, protocolType: Node)? {
        guard let entityNode = entityNode(ofSymbolNamed: symbolName), entityNode.kind == .associatedTypeDescriptor,
              let referenceNode = entityNode.firstChild, referenceNode.kind == .dependentAssociatedTypeRef,
              referenceNode.children.count == 2,
              let identifierNode = referenceNode.children.first, identifierNode.kind == .identifier,
              let name = identifierNode.text, !name.isEmpty,
              let protocolType = referenceNode.children.last, isProtocolType(protocolType)
        else { return nil }
        return (name, protocolType)
    }

    /// The protocol a requirements base descriptor (`…TL`) belongs to, as
    /// the `type(protocol)` node the symbol demangles to; `nil` for any
    /// other symbol.
    static func protocolType(ofRequirementsBaseDescriptorNamed symbolName: String) -> Node? {
        guard let entityNode = entityNode(ofSymbolNamed: symbolName), entityNode.kind == .protocolRequirementsBaseDescriptor,
              entityNode.children.count == 1, let protocolType = entityNode.firstChild, isProtocolType(protocolType)
        else { return nil }
        return protocolType
    }

    /// Whether the requirements base `requirementsBaseName` and the
    /// associated type descriptor `associatedTypeDescriptorName` belong to
    /// one protocol — the same protocol node, not only the same name.
    static func belongToOneProtocol(requirementsBaseNamed requirementsBaseName: String, associatedTypeDescriptorNamed associatedTypeDescriptorName: String) -> Bool {
        guard let requirementsProtocol = protocolType(ofRequirementsBaseDescriptorNamed: requirementsBaseName),
              let member = associatedType(ofDescriptorNamed: associatedTypeDescriptorName)
        else { return false }
        return member.protocolType == requirementsProtocol
    }

    /// The symbol the compiler names the requirements base of the protocol
    /// `protocolType` — a `type(protocol)` node — with (`…TL`), spelled as
    /// the remangler spells it, with the symbol table's leading underscore.
    /// What names a requirements base an image no longer has a symbol for:
    /// the protocol's own descriptor says which protocol it is, and this is
    /// the name a symbol of it would carry. `nil` for any other node, and
    /// when the name does not read back as that protocol's requirements base.
    static func requirementsBaseDescriptorSymbolName(ofProtocol protocolType: Node) -> String? {
        guard isProtocolType(protocolType),
              let symbolName = try? mangleAsString(Node.createTransient(kind: .global, children: [
                  Node.createTransient(kind: .protocolRequirementsBaseDescriptor, children: [protocolType]),
              ])),
              Self.protocolType(ofRequirementsBaseDescriptorNamed: symbolName) == protocolType
        else { return nil }
        return symbolName
    }

    /// The symbol the compiler names the descriptor of the associated type
    /// `memberName` of the protocol `protocolType` with (`…Tl`), spelled as
    /// ``requirementsBaseDescriptorSymbolName(ofProtocol:)`` spells its
    /// own. `nil` for a node that is no `type(protocol)`, an empty member
    /// name, and a name that does not read back as that member of that
    /// protocol.
    static func associatedTypeDescriptorSymbolName(memberNamed memberName: String, ofProtocol protocolType: Node) -> String? {
        guard isProtocolType(protocolType), !memberName.isEmpty,
              let symbolName = try? mangleAsString(Node.createTransient(kind: .global, children: [
                  Node.createTransient(kind: .associatedTypeDescriptor, children: [
                      Node.createTransient(kind: .dependentAssociatedTypeRef, children: [
                          Node.createTransient(kind: .identifier, text: memberName),
                          protocolType,
                      ]),
                  ]),
              ])),
              let member = associatedType(ofDescriptorNamed: symbolName),
              member.name == memberName, member.protocolType == protocolType
        else { return nil }
        return symbolName
    }

    /// The one entity a symbol names — the child of its `global` node.
    /// Demangled transiently; the tree is read and dropped.
    private static func entityNode(ofSymbolNamed symbolName: String) -> Node? {
        guard let symbolNode = try? demangleAsNodeTransient(symbolName),
              symbolNode.kind == .global, symbolNode.children.count == 1
        else { return nil }
        return symbolNode.firstChild
    }

    private static func isProtocolType(_ node: Node) -> Bool {
        node.kind == .type && node.children.count == 1 && node.firstChild?.kind == .protocol
    }
}

/// What the evaluator asks its surroundings for: what a call target is, and
/// what a pointer-sized word in the binary holds.
///
/// A protocol so the evaluator runs from synthesized instruction sequences
/// with a tabled environment, the same way the shape recognizer does.
public protocol ThunkEvaluationEnvironment {
    func callee(at address: UInt64) -> ThunkCallee
    /// The address stored at `address`, with any rebase applied; `nil` when
    /// the word is not a pointer the environment can read.
    func pointer(at address: UInt64) -> UInt64?
    /// The symbol the pointer-sized slot at `address` binds to or rebases
    /// onto (a GOT slot's), when the environment can name it.
    func slotSymbolName(at address: UInt64) -> String?
    /// The function the pointer-sized slot at `slotAddress` *binds* to by
    /// name: a standalone file's GOT entry for another image's function,
    /// which holds no address until dyld fills it in. `.unknown` when the
    /// slot is not a bind or the name cannot be classified. A slot that
    /// already holds an address (a rebase) is read through ``pointer(at:)``.
    func callee(boundInSlotAt slotAddress: UInt64) -> ThunkCallee
    /// The name the pointer-sized slot at `slotAddress` *binds* to, when that
    /// name is an opaque type descriptor's (`…QOMQ`): another image's
    /// descriptor a standalone file hands `swift_getOpaqueTypeMetadata2`,
    /// which the file holds no address for. `nil` for any other slot — a
    /// bind the environment cannot classify holds a value nobody knows.
    func opaqueTypeDescriptorName(boundInSlotAt slotAddress: UInt64) -> String?
    /// The instructions of the function starting at `address`, when it is
    /// code the environment can decode — how the evaluator follows a call
    /// into a function it cannot name. `nil` when the address is not code
    /// the environment can read.
    func instructions(ofFunctionAt address: UInt64) -> [ThunkInstruction]?
    /// The slots of the arguments buffer `swift_getOpaqueTypeMetadata2` is
    /// handed for an opaque type descriptor: the key arguments of the
    /// declaration the opaque type belongs to — its descriptor's, less the
    /// opaque result types themselves and the requirements rooted at them.
    /// `nil` when the descriptor cannot be read.
    func argumentSlots(ofOpaqueTypeDescriptor descriptor: ThunkTypeExpression.OpaqueTypeDescriptorReference) -> [ThunkArgumentSlot]?
    /// The data symbol the pointer-sized slot at `slotAddress` *binds* to by
    /// name, when the name is one of the kinds the evaluator uses — a
    /// standalone file's GOT entry for another image's metadata record or
    /// descriptor, which holds no address until dyld fills it in. `nil` for
    /// any other slot.
    func dataSymbol(boundInSlotAt slotAddress: UInt64) -> ThunkBoundDataSymbol?
    /// The data symbol at `address` in the image, when it is one of the
    /// kinds the evaluator uses — what a slot that rebases onto an address
    /// points at.
    func dataSymbol(at address: UInt64) -> ThunkBoundDataSymbol?
    /// `count` 32-bit words of the image's data at `address` — a function
    /// type's parameter flags array. `nil` when the words cannot be read.
    func uint32Values(at address: UInt64, count: Int) -> [UInt32]?
    /// The NUL-terminated string at `address` in the image, without the
    /// terminator — the name a back-deployment shim hands `dlsym`, a tuple
    /// type's labels string. `nil`
    /// when it cannot be read.
    func cString(at address: UInt64) -> String?
    /// The name the Objective-C runtime knows the class object at `address`
    /// in the image by — what a class reference that rebases onto one of
    /// the image's own classes points at. `nil` for an address that is no
    /// class object the image lists, or one whose name cannot be read.
    func objCClassRuntimeName(at address: UInt64) -> String?
    /// The name of another image's function a call to `address` reaches
    /// through the image's stubs — a slot that binds by name, spelled as the
    /// bind spells it (`_dlsym`, `_dispatch_once`). `nil` for an address
    /// that is no such stub.
    func importedFunctionName(calledAt address: UInt64) -> String?
}

extension ThunkEvaluationEnvironment {
    public func callee(boundInSlotAt slotAddress: UInt64) -> ThunkCallee { .unknown }
    public func opaqueTypeDescriptorName(boundInSlotAt slotAddress: UInt64) -> String? { nil }
    public func instructions(ofFunctionAt address: UInt64) -> [ThunkInstruction]? { nil }
    public func argumentSlots(ofOpaqueTypeDescriptor descriptor: ThunkTypeExpression.OpaqueTypeDescriptorReference) -> [ThunkArgumentSlot]? { nil }
    public func dataSymbol(boundInSlotAt slotAddress: UInt64) -> ThunkBoundDataSymbol? { nil }
    public func dataSymbol(at address: UInt64) -> ThunkBoundDataSymbol? { nil }
    public func uint32Values(at address: UInt64, count: Int) -> [UInt32]? { nil }
    public func cString(at address: UInt64) -> String? { nil }
    public func objCClassRuntimeName(at address: UInt64) -> String? { nil }
    public func importedFunctionName(calledAt address: UInt64) -> String? { nil }
}

/// Knows nothing: every call is unknown, every word unreadable. What the
/// shape recognizer used before construction could be read, and what its
/// synthesized-sequence tests still run against.
public struct EmptyThunkEvaluationEnvironment: ThunkEvaluationEnvironment {
    public init() {}
    public func callee(at address: UInt64) -> ThunkCallee { .unknown }
    public func pointer(at address: UInt64) -> UInt64? { nil }
    public func slotSymbolName(at address: UInt64) -> String? { nil }
}

extension ThunkTypeExpression {
    /// Whether the term is made of at most `limit` nodes. Counts no further
    /// than that, so asking costs no more than the limit whatever the term.
    func hasAtMost(nodeCount limit: Int) -> Bool {
        var remainingNodeCount = limit
        return countsWithin(&remainingNodeCount)
    }

    private func countsWithin(_ remainingNodeCount: inout Int) -> Bool {
        guard remainingNodeCount > 0 else { return false }
        remainingNodeCount -= 1
        switch self {
        case .argument, .constantMetadata, .instantiatedFromMangledName, .namedByAccessorSymbol, .namedByMetadataSymbol, .objCClass:
            return true
        case .bound(_, let typeArguments), .opaqueType(_, _, let typeArguments):
            return Self.countWithin(&remainingNodeCount, typeArguments)
        case .associatedType(let baseType, _):
            return baseType.countsWithin(&remainingNodeCount)
        case .tuple(let elements):
            return Self.countWithin(&remainingNodeCount, elements.map(\.type))
        case .function(let functionType):
            var types = functionType.parameters.map(\.type) + [functionType.result]
            if case .typed(let thrownType) = functionType.throwing { types.append(thrownType) }
            if case .globalActor(let actorType) = functionType.isolation { types.append(actorType) }
            return Self.countWithin(&remainingNodeCount, types)
        }
    }

    private static func countWithin(_ remainingNodeCount: inout Int, _ expressions: [ThunkTypeExpression]) -> Bool {
        for expression in expressions where !expression.countsWithin(&remainingNodeCount) { return false }
        return true
    }
}
